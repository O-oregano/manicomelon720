# Auditoría e integración de motores en Texel

## Objetivo

Usar Texel como única aplicación iOS y punto de entrada para los sistemas compatibles. XeniOS y DukeX no deben seguir siendo dependencias obligatorias de aplicaciones compañeras en el resultado final.

## Estado de partida verificado

- La rama `feature/xenios-integration` contiene los workflows y documentación de compilación, pero no incluye el código fuente de Texel.
- El workflow de archivo descarga Texel 1.0.5 desde la distribución oficial y verifica el SHA-256 antes de compilar.
- XeniOS ya tiene un workflow de IPA compañera. Su build independiente no demuestra que su motor pueda cargarse dentro de Texel.
- DukeX usa xemu/QEMU y dependencias nativas; su IPA independiente tampoco demuestra que el motor pueda integrarse como una biblioteca embebida.
- La auditoría debe basarse en la versión exacta de Texel que se empaqueta, no en suposiciones sobre una API Libretro.

## Fase 1 — Auditoría automatizada

El workflow `.github/workflows/audit-texel-engine-architecture.yml` descarga y verifica Texel 1.0.5, enumera sus fuentes y targets Xcode y busca:

- protocolos, clases, registros y gestores de cores;
- puntos de entrada para cargar, iniciar y detener juegos;
- interfaces de renderizado, audio, mandos y sistema de archivos;
- frameworks, bibliotecas dinámicas y configuración de enlazado;
- estructura de los XCFrameworks y recursos que ya empaqueta Texel.

El resultado se publica como artifact `texel-engine-architecture-audit`.

## Fase 2 — Adaptadores nativos

Después de revisar el informe, diseñar una interfaz interna estable para los motores, con ciclo de vida explícito (crear, configurar, cargar contenido, ejecutar, pausar, detener y liberar recursos).

No asumir que ambos motores pueden convertirse en XCFrameworks sin cambios. Xenia y xemu tienen runtimes, subsistemas gráficos y requisitos de memoria/JIT propios. Cada motor necesita una prueba de concepto de compilación y enlace antes de modificar la aplicación principal.

## Fase 3 — Integración por separado

1. Evaluar Xenia primero: identificar qué partes de la app XeniOS son UI/plataforma y cuáles son el runtime reutilizable. Probar si el runtime puede enlazarse en el proceso de Texel y recibir una superficie Metal, audio, entrada y rutas de archivos administradas por Texel.
2. Evaluar xemu/QEMU de DukeX: revisar la API de su shell iOS, el ciclo de vida del core, la estrategia Vulkan/MoltenVK y la viabilidad de compilar sus dependencias como librerías embebidas.
3. Mantener cada prueba aislada y medir tamaño, memoria, estabilidad y requisitos de JIT.

## Fase 4 — Una sola IPA

Sólo cuando cada motor pueda iniciarse y detenerse desde un adaptador dentro del proceso de Texel:

- añadir sus bibliotecas y recursos al target de Texel;
- conectar los sistemas al catálogo y a la interfaz de Texel;
- conservar BIOS, firmware, claves y juegos fuera del repositorio y aportados legalmente por el usuario;
- generar una IPA unificada y probar instalación, apertura, carga de contenido y ejecución real en el dispositivo objetivo.

## Protección de ramas y criterios de aceptación

- Esta auditoría parte de `feature/xenios-integration` en la rama independiente `feature/texel-engine-audit`.
- No modifica `main`, no altera el IPA estable de Texel y no fusiona el PR de XeniOS.
- Ningún motor se marcará como integrado hasta demostrar que se ejecuta dentro del proceso de Texel, sin abrir otra aplicación.
- Revisar licencias y avisos de cada motor y dependencia antes de distribuir una IPA combinada.
- La apertura de la app no equivale a validar JIT ni compatibilidad de juegos.
