# VÉRA STUDIO — Tienda Online con Supabase (SQL) y Microsoft Clarity

Proyecto de comercio electrónico para **VÉRA STUDIO** conectado a **Supabase (PostgreSQL)** para registro atómico de transacciones, descuento de stock en tiempo real y pista de auditoría, junto con **Microsoft Clarity** para auditoría de experiencia de usuario (UX) y protección de datos sensibles, listo para desplegar en **GitHub Pages**.

---

## Estructura del proyecto

- `index.html`: Tienda online lista para producción en GitHub Pages (catálogo, variantes, carrito, checkout con validaciones para Ecuador, integración con Supabase RPC y eventos/máscaras de Microsoft Clarity).
- `schema.sql`: Script PostgreSQL para Supabase con tablas (`productos`, `transacciones`, `detalle_transacciones`, `auditoria_transacciones`), trigger de auditoría, función RPC `registrar_transaccion`, políticas RLS, datos semilla y consultas de auditoría.
- `vera_studio_blusa_aura_corregida.html`: Archivo base original de respaldo.

---

## Guía paso a paso de configuración y despliegue

### 1. Configurar la base de datos en Supabase y obtener credenciales

1. Inicia sesión en [https://supabase.com](https://supabase.com) y crea un nuevo proyecto (elige una contraseña segura para la base de datos y la región más cercana).
2. En el menú lateral izquierdo, abre **SQL Editor** y haz clic en **New query**.
3. Abre el archivo `schema.sql` de este repositorio, copia todo su contenido, pégalo en el editor y presiona **Run**.
   - Verifica en **Table Editor** que se hayan creado las 4 tablas y que `productos` contenga las 8 prendas iniciales.
4. Ve a **Project Settings** (ícono de engranaje) → **API** (o **Data API** / **API Keys**) y copia estos dos valores:
   - **Project URL** (`SUPABASE_URL`), por ejemplo: `https://xxxxxxxxxxxx.supabase.co`
   - **Project API Key (`anon` / `public`)** (`SUPABASE_ANON_KEY`), clave pública segura para usar en el navegador gracias a RLS.
   - *(Nunca uses la clave `service_role` en el frontend).*

---

### 2. Crear proyecto en Microsoft Clarity (modo Strict) y obtener `CLARITY_ID`

1. Ingresa a [https://clarity.microsoft.com](https://clarity.microsoft.com) e inicia sesión.
2. Haz clic en **New project**, asigna el nombre `VERA STUDIO` e ingresa la URL donde se publicará tu tienda (por ejemplo, `https://tu-usuario.github.io/nombre-repo/`).
3. Ve a **Settings** → **Masking** y selecciona el modo **Strict** (enmascara todo texto sensible de entrada automáticamente; además, `index.html` ya incluye `data-clarity-mask="true"` explícito en cédula/RUC, correo, teléfonos, dirección y panel de tarjeta).
4. Ve a **Settings** → **Overview** (o **Setup**) y copia el **Project ID** (`CLARITY_ID`), una cadena alfanumérica corta como `abcd1234ef` que aparece en la URL o dentro del código de seguimiento (`https://www.clarity.ms/tag/TU_ID`).

---

### 3. Reemplazar los 3 placeholders en `index.html`

Abre `index.html` y reemplaza exactamente estos 3 marcadores:

1. **En el `<head>` (snippet de Clarity):**
   - Busca `PEGA_AQUI_TU_CLARITY_ID` (aparece en la validación inicial y al final del snippet) o reemplaza todas las ocurrencias de `PEGA_AQUI_TU_CLARITY_ID` por tu ID real de Clarity.
2. **Al inicio del `<script>` principal (constantes de Supabase):**
   ```js
   const SUPABASE_URL = 'PEGA_AQUI_TU_SUPABASE_URL';
   const SUPABASE_ANON_KEY = 'PEGA_AQUI_TU_SUPABASE_ANON_KEY';
   ```
   Pega tu URL y tu clave `anon public`.

> **Nota de respaldo:** Mientras alguno de los placeholders siga sin reemplazarse, la tienda seguirá mostrando el catálogo local sin errores fatales en consola y mostrará un aviso informativo al intentar confirmar un pedido.

---

### 4. Subir el repositorio a GitHub y activar GitHub Pages

1. Crea un repositorio nuevo en GitHub (público, para usar GitHub Pages gratis).
2. Desde la terminal en esta carpeta, inicializa y sube los archivos:
   ```bash
   git init
   git add index.html schema.sql README.md
   git commit -m "Integracion VERA STUDIO con Supabase SQL y Microsoft Clarity"
   git branch -M main
   git remote add origin https://github.com/TU_USUARIO/TU_REPOSITORIO.git
   git push -u origin main
   ```
3. En tu repositorio de GitHub, entra a **Settings** → **Pages**.
4. En **Build and deployment** → **Source**, elige **Deploy from a branch**, selecciona la rama `main` y la carpeta `/ (root)`, y haz clic en **Save**.
5. Espera 1–2 minutos y abre la URL pública generada (`https://TU_USUARIO.github.io/TU_REPOSITORIO/`).

---

### 5. Realizar una compra de prueba y auditar resultados

1. Abre la tienda publicada en GitHub Pages:
   - Selecciona una prenda (ej. *Blusa Aura*), elige talla y color, agrégala a la bolsa y abre el checkout.
   - Provoca primero un error de validación (por ejemplo, deja un campo vacío y pulsa **CONFIRMAR PEDIDO**) para comprobar el rastreo de fricción UX.
   - Luego completa el formulario con datos de prueba válidos y confirma el pedido. Anota el código generado (`VERA-XXXXXXXX`).
2. **Verificar en Supabase (SQL):**
   - En **Table Editor**:
     - `transacciones`: confirma la fila `VERA-XXXXXXXX` y verifica que en `detalle_pago` **solo** aparezcan los últimos 4 dígitos y el plazo (nunca tarjeta completa, vencimiento ni CVV).
     - `detalle_transacciones`: verifica las prendas, tallas, colores y cantidades compradas.
     - `productos`: comprueba que el `stock` disminuyó exactamente en la cantidad comprada (y recarga la web para ver el nuevo stock sincronizado).
     - `auditoria_transacciones`: comprueba el registro automático creado por el trigger `trg_auditar_transaccion`.
   - En **SQL Editor**: descomenta y ejecuta las **3 consultas de auditoría** ubicadas al final de `schema.sql` (resumen de ventas e IVA por método de pago, historial de estados y alertas de stock bajo).
3. **Verificar en Microsoft Clarity:**
   - Espera unos minutos a que Clarity procese la sesión y entra a **Recordings** o **Dashboard**.
   - Filtra grabaciones usando **Filters** → **Custom tags** (`order_id`, `metodo_pago`, `rango_total`, `ultimo_error`) o **Smart events / Custom events** (`abrir_carrito`, `iniciar_checkout`, `checkout_error_validacion`, `pedido_confirmado`).
   - Reproduce la grabación y verifica que todos los campos personales y de tarjeta aparezcan enmascarados con asteriscos/bloques ocultos.
