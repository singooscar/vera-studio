-- =============================================================================
-- VÉRA STUDIO · Esquema SQL para Supabase (PostgreSQL)
-- Transacciones, control de stock en tiempo real, auditoría y RLS
-- =============================================================================

-- 1. TABLA: productos
CREATE TABLE IF NOT EXISTS public.productos (
  id INTEGER PRIMARY KEY,
  nombre VARCHAR(150) NOT NULL,
  categoria VARCHAR(50) NOT NULL,
  tipo VARCHAR(50) NOT NULL,
  precio_sin_iva NUMERIC(10, 2) NOT NULL CHECK (precio_sin_iva >= 0),
  stock INTEGER NOT NULL DEFAULT 0 CHECK (stock >= 0)
);

-- 2. TABLA: transacciones
-- Nota de seguridad financiera: NUNCA se almacena número completo de tarjeta,
-- fecha de vencimiento ni CVV. Solo marca, últimos 4 dígitos y plazo en detalle_pago.
CREATE TABLE IF NOT EXISTS public.transacciones (
  id VARCHAR(30) PRIMARY KEY, -- Ej. VERA-12345678
  fecha TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  cliente_nombre VARCHAR(150) NOT NULL,
  cliente_doc VARCHAR(20) NOT NULL,
  cliente_email VARCHAR(150) NOT NULL,
  cliente_telefono VARCHAR(20) NOT NULL,
  ciudad VARCHAR(100) NOT NULL,
  direccion TEXT NOT NULL,
  metodo_pago VARCHAR(80) NOT NULL,
  detalle_pago VARCHAR(150),
  subtotal NUMERIC(10, 2) NOT NULL CHECK (subtotal >= 0),
  iva_tasa NUMERIC(5, 4) NOT NULL CHECK (iva_tasa >= 0),
  iva_monto NUMERIC(10, 2) NOT NULL CHECK (iva_monto >= 0),
  total NUMERIC(10, 2) NOT NULL CHECK (total >= 0),
  estado VARCHAR(80) NOT NULL
);

-- 3. TABLA: detalle_transacciones
CREATE TABLE IF NOT EXISTS public.detalle_transacciones (
  id BIGSERIAL PRIMARY KEY,
  transaccion_id VARCHAR(30) NOT NULL REFERENCES public.transacciones(id) ON DELETE CASCADE,
  producto_id INTEGER NOT NULL REFERENCES public.productos(id) ON DELETE RESTRICT,
  nombre_producto VARCHAR(150) NOT NULL,
  talla VARCHAR(20) NOT NULL,
  color VARCHAR(50) NOT NULL,
  cantidad INTEGER NOT NULL CHECK (cantidad > 0),
  precio_unitario NUMERIC(10, 2) NOT NULL CHECK (precio_unitario >= 0)
);

-- 4. TABLA: auditoria_transacciones
CREATE TABLE IF NOT EXISTS public.auditoria_transacciones (
  id BIGSERIAL PRIMARY KEY,
  transaccion_id VARCHAR(30) NOT NULL REFERENCES public.transacciones(id) ON DELETE CASCADE,
  estado_anterior VARCHAR(80),
  estado_nuevo VARCHAR(80) NOT NULL,
  fecha_cambio TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  observacion TEXT
);

-- Índices recomendados para desempeño de consultas y auditoría
CREATE INDEX IF NOT EXISTS idx_detalle_transaccion_id ON public.detalle_transacciones(transaccion_id);
CREATE INDEX IF NOT EXISTS idx_auditoria_transaccion_id ON public.auditoria_transacciones(transaccion_id);
CREATE INDEX IF NOT EXISTS idx_transacciones_fecha ON public.transacciones(fecha DESC);

-- =============================================================================
-- 5. TRIGGER DE AUDITORÍA AUTOMÁTICA
-- =============================================================================
CREATE OR REPLACE FUNCTION public.fn_auditar_transaccion()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    INSERT INTO public.auditoria_transacciones (
      transaccion_id,
      estado_anterior,
      estado_nuevo,
      fecha_cambio,
      observacion
    ) VALUES (
      NEW.id,
      NULL,
      NEW.estado,
      NOW(),
      'Creación inicial del pedido (' || NEW.metodo_pago || ')'
    );
  ELSIF TG_OP = 'UPDATE' AND NEW.estado IS DISTINCT FROM OLD.estado THEN
    INSERT INTO public.auditoria_transacciones (
      transaccion_id,
      estado_anterior,
      estado_nuevo,
      fecha_cambio,
      observacion
    ) VALUES (
      NEW.id,
      OLD.estado,
      NEW.estado,
      NOW(),
      'Actualización de estado del pedido'
    );
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_auditar_transaccion ON public.transacciones;

CREATE TRIGGER trg_auditar_transaccion
AFTER INSERT OR UPDATE OF estado ON public.transacciones
FOR EACH ROW
EXECUTE FUNCTION public.fn_auditar_transaccion();

-- =============================================================================
-- 6. FUNCIÓN RPC ATÓMICA: registrar_transaccion(p_orden jsonb, p_items jsonb)
-- =============================================================================
CREATE OR REPLACE FUNCTION public.registrar_transaccion(p_orden JSONB, p_items JSONB)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_item JSONB;
  v_prod_id INTEGER;
  v_cantidad INTEGER;
  v_stock_actual INTEGER;
  v_nombre_prod VARCHAR(150);
  v_transaccion_id VARCHAR(30);
BEGIN
  -- Validaciones básicas de entrada
  IF p_orden IS NULL OR p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'El pedido debe incluir datos de la orden y al menos un producto.';
  END IF;

  v_transaccion_id := p_orden->>'id';
  IF v_transaccion_id IS NULL OR length(trim(v_transaccion_id)) = 0 THEN
    RAISE EXCEPTION 'Identificador de transacción inválido.';
  END IF;

  -- Paso 1: Validar stock bloqueando las filas involucradas (FOR UPDATE)
  -- Primero validamos cantidades agregadas por producto_id en caso de múltiples variantes (talla/color) de la misma prenda
  FOR v_prod_id, v_cantidad IN
    SELECT
      (elem->>'id')::INTEGER AS pid,
      SUM((elem->>'quantity')::INTEGER) AS qty
    FROM jsonb_array_elements(p_items) AS elem
    GROUP BY (elem->>'id')::INTEGER
    ORDER BY (elem->>'id')::INTEGER
  LOOP
    IF v_cantidad IS NULL OR v_cantidad <= 0 THEN
      RAISE EXCEPTION 'Cantidad inválida para el producto ID %.', v_prod_id;
    END IF;

    SELECT stock, nombre
      INTO v_stock_actual, v_nombre_prod
      FROM public.productos
     WHERE id = v_prod_id
       FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'El producto con ID % no existe en el catálogo.', v_prod_id;
    END IF;

    IF v_stock_actual < v_cantidad THEN
      RAISE EXCEPTION 'Stock insuficiente para "%": disponibles %, solicitados %.', v_nombre_prod, v_stock_actual, v_cantidad;
    END IF;
  END LOOP;

  -- Paso 2: Insertar cabecera en transacciones (dispara trg_auditar_transaccion)
  INSERT INTO public.transacciones (
    id,
    fecha,
    cliente_nombre,
    cliente_doc,
    cliente_email,
    cliente_telefono,
    ciudad,
    direccion,
    metodo_pago,
    detalle_pago,
    subtotal,
    iva_tasa,
    iva_monto,
    total,
    estado
  ) VALUES (
    v_transaccion_id,
    COALESCE((p_orden->>'date')::TIMESTAMPTZ, NOW()),
    trim(p_orden->>'name'),
    trim(p_orden->>'document'),
    trim(p_orden->>'email'),
    trim(p_orden->>'phone'),
    trim(p_orden->>'city'),
    trim(p_orden->>'address'),
    trim(p_orden->>'payment'),
    NULLIF(trim(COALESCE(p_orden->>'paymentDetail', '')), ''),
    ROUND((p_orden->>'subtotal')::NUMERIC, 2),
    (p_orden->>'ivaRate')::NUMERIC,
    ROUND((p_orden->>'iva')::NUMERIC, 2),
    ROUND((p_orden->>'total')::NUMERIC, 2),
    trim(p_orden->>'status')
  );

  -- Paso 3: Insertar ítems en detalle_transacciones y descontar stock en productos
  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
  LOOP
    v_prod_id := (v_item->>'id')::INTEGER;
    v_cantidad := (v_item->>'quantity')::INTEGER;

    INSERT INTO public.detalle_transacciones (
      transaccion_id,
      producto_id,
      nombre_producto,
      talla,
      color,
      cantidad,
      precio_unitario
    ) VALUES (
      v_transaccion_id,
      v_prod_id,
      COALESCE(v_item->>'name', 'Prenda VÉRA'),
      COALESCE(v_item->>'size', 'Única'),
      COALESCE(v_item->>'color', 'Estándar'),
      v_cantidad,
      ROUND((v_item->>'price')::NUMERIC, 2)
    );

    UPDATE public.productos
       SET stock = stock - v_cantidad
     WHERE id = v_prod_id;
  END LOOP;

  RETURN jsonb_build_object(
    'ok', true,
    'transaccion_id', v_transaccion_id
  );
END;
$$;

-- =============================================================================
-- 7. SEGURIDAD: ROW LEVEL SECURITY (RLS) Y PERMISOS PARA ROL anon
-- =============================================================================
ALTER TABLE public.productos ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.transacciones ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.detalle_transacciones ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.auditoria_transacciones ENABLE ROW LEVEL SECURITY;

-- Lectura pública únicamente sobre el catálogo de productos
DROP POLICY IF EXISTS "Lectura publica de productos" ON public.productos;
CREATE POLICY "Lectura publica de productos"
  ON public.productos
  FOR SELECT
  TO anon, authenticated
  USING (true);

-- No se crean políticas INSERT/UPDATE/SELECT abiertas para anon en transacciones,
-- detalle_transacciones ni auditoria_transacciones; toda escritura ocurre de forma
-- controlada mediante la función RPC SECURITY DEFINER.

GRANT USAGE ON SCHEMA public TO anon, authenticated;
GRANT SELECT ON public.productos TO anon, authenticated;
REVOKE ALL ON FUNCTION public.registrar_transaccion(JSONB, JSONB) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.registrar_transaccion(JSONB, JSONB) TO anon, authenticated;

-- =============================================================================
-- 8. DATOS SEMILLA: 8 PRODUCTOS EXACTOS DE VÉRA STUDIO (precios sin IVA)
-- =============================================================================
INSERT INTO public.productos (id, nombre, categoria, tipo, precio_sin_iva, stock)
VALUES
  (1, 'Blusa Aura',         'Mujer',  'Blusas',     22.00, 12),
  (2, 'Vestido Siena',      'Mujer',  'Vestidos',   38.00,  8),
  (3, 'Pantalón Verona',    'Mujer',  'Pantalones', 32.00, 10),
  (4, 'Chaqueta Nube',      'Mujer',  'Chaquetas',  45.00,  5),
  (5, 'Camiseta Essential', 'Hombre', 'Camisetas',  18.00, 20),
  (6, 'Camisa Oxford',      'Hombre', 'Camisas',    29.00,  9),
  (7, 'Pantalón Urban',     'Hombre', 'Pantalones', 35.00,  7),
  (8, 'Chaqueta Norte',     'Hombre', 'Chaquetas',  52.00,  4)
ON CONFLICT (id) DO UPDATE SET
  nombre         = EXCLUDED.nombre,
  categoria      = EXCLUDED.categoria,
  tipo           = EXCLUDED.tipo,
  precio_sin_iva = EXCLUDED.precio_sin_iva,
  stock          = EXCLUDED.stock;

-- =============================================================================
-- 9. CONSULTAS DE AUDITORÍA (listas para copiar y ejecutar en SQL Editor)
-- =============================================================================

/*
-- CONSULTA 1: Resumen de ventas totales, IVA recaudado y ticket promedio por método de pago
SELECT
  metodo_pago,
  COUNT(*)                       AS total_pedidos,
  ROUND(SUM(subtotal), 2)        AS ventas_sin_iva,
  ROUND(SUM(iva_monto), 2)       AS iva_recaudado,
  ROUND(SUM(total), 2)           AS ventas_totales,
  ROUND(AVG(total), 2)           AS ticket_promedio
FROM public.transacciones
GROUP BY metodo_pago
ORDER BY ventas_totales DESC;
*/

/*
-- CONSULTA 2: Listado de transacciones con su historial de cambios en auditoria_transacciones
SELECT
  t.id                           AS pedido_id,
  t.fecha                        AS fecha_pedido,
  t.cliente_nombre,
  t.metodo_pago,
  t.detalle_pago,
  t.total,
  a.estado_anterior,
  a.estado_nuevo,
  a.fecha_cambio,
  a.observacion
FROM public.transacciones t
JOIN public.auditoria_transacciones a
  ON a.transaccion_id = t.id
ORDER BY a.fecha_cambio DESC, a.id DESC;
*/

/*
-- CONSULTA 3: Productos con stock bajo (<= 5 unidades) o agotado (0 unidades)
SELECT
  id,
  nombre,
  categoria,
  tipo,
  precio_sin_iva,
  stock,
  CASE
    WHEN stock = 0 THEN 'AGOTADO'
    WHEN stock <= 5 THEN 'STOCK BAJO'
    ELSE 'DISPONIBLE'
  END AS alerta_inventario
FROM public.productos
WHERE stock <= 5
ORDER BY stock ASC, id ASC;
*/
