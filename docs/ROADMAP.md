# manicomelon720 — hoja de ruta

## Objetivo
Crear una aplicación iOS basada en Texel, con identidad propia y un proceso reproducible de compilación para generar un IPA instalable.

## Decisiones actuales
- Nombre: manicomelon720.
- Base técnica: fork de Texel.
- Deployment target inicial: iOS 18.0.
- Dispositivo objetivo de pruebas: iPhone 17 Pro.
- JIT: fuera del primer hito. El motor actual de Texel utiliza intérpretes optimizados y no requiere JIT para arrancar.
- StikDebug se considera una herramienta externa opcional; no se fusionará su IPA con la aplicación.
- No incluir ROMs, BIOS, firmware, claves ni archivos de pairing.

## Fases

### 1. Preparación del código fuente
- Importar Texel y sus submódulos respetando las licencias.
- Revisar scripts de compilación, dependencias, targets y schemes reales.
- Sustituir bundle identifier, nombre visible, iconos y referencias de marca.
- Revisar entitlements y servicios de terceros antes de compilar.

### 2. Compilación reproducible
- Configurar GitHub Actions en un runner macOS compatible con Xcode.
- Generar el proyecto con XcodeGen si la estructura upstream lo requiere.
- Compilar primero sin firma para validar el código.
- Publicar el IPA sin firmar como artifact de CI, si la compilación termina correctamente.

### 3. Instalación y pruebas
- Firmar localmente con el método de instalación elegido por el usuario.
- Probar instalación, apertura, carga de contenido legal del usuario y funcionamiento de los cores.
- Registrar errores específicos del dispositivo y versión de iOS.

### 4. Evaluación opcional de JIT
- Investigar compatibilidad real con la versión de iOS probada.
- Integrar un helper sólo si un core concreto lo necesita.
- Mantener pairing files y credenciales exclusivamente en el dispositivo del usuario.

## Criterios de aceptación del primer hito
1. El proyecto compila en CI sin secretos ni certificados personales.
2. Se genera un IPA sin firmar como artifact.
3. Se documentan los pasos de firma e instalación.
4. No se afirma compatibilidad con un dispositivo o versión de iOS hasta completar pruebas reales.

## Licencias
Texel y cada core/dependencia conservan sus licencias y avisos originales. Antes de distribuir builds se revisarán las obligaciones de cada componente.
