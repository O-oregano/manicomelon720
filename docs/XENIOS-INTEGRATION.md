# Integración XeniOS en manicomelon720

## Decisión de arquitectura

XeniOS se incorpora inicialmente como **aplicación compañera independiente**, no como un core dentro de Texel. El proyecto upstream contiene su propio launcher iOS, su runtime C++/Metal, su sistema de archivos y sus pantallas de biblioteca. No expone actualmente un framework XCFramework/Libretro que pueda añadirse directamente a Texel.

La compilación de XeniOS se mantiene en un workflow separado. Esto protege el IPA de Texel que ya compila y permite validar XeniOS sin cambiar el target de iOS 18 de Texel.

## Fuente fijada

- Repositorio: https://github.com/xenios-jp/XeniOS
- Rama upstream: `xenios`
- Commit fijado para la primera prueba: `ab7a8608fc9953f947c94114650cd7b50df20c10`
- Licencia declarada: BSD-3-Clause.
- No se incluyen juegos, dumps, firmware, claves ni datos de usuario.

El commit se fija para que el build sea reproducible. Las actualizaciones upstream se harán mediante cambios explícitos del pin, no siguiendo la rama móvil automáticamente.

## Requisitos y límites confirmados

- XeniOS declara iOS/iPadOS 26.0 como versión mínima; Texel sigue teniendo iOS 18.0 como mínimo.
- Por esa diferencia, XeniOS no se puede integrar como un componente cargable en el mismo binario de Texel manteniendo compatibilidad con iOS 18.
- El iPhone 17 Pro con iOS 27.3 supera el mínimo declarado, pero esto no garantiza compatibilidad de todos los juegos ni rendimiento.
- Para ejecutar juegos, XeniOS requiere JIT. Su documentación actual también exige StikDebug y LocalDevVPN; la disponibilidad y compatibilidad de esos componentes debe comprobarse en el dispositivo antes de prometer ejecución.
- La primera entrega de CI será un IPA independiente con firma ad-hoc y entitlements de XeniOS, preparado para volver a firmarse con el método de instalación elegido. No contiene certificados personales ni firma de distribución. La instalación y el arranque se probarán aparte.

## Fases

1. Compilar la revisión fijada de XeniOS en un runner macOS con Xcode 27.
2. Generar y validar el IPA de XeniOS como artifact independiente.
3. Probar instalación y apertura en el iPhone objetivo.
4. Probar el flujo JIT de acuerdo con la documentación vigente y las herramientas realmente disponibles.
5. Diseñar un acceso desde el ecosistema manicomelon720 (por ejemplo, una ficha/atajo que abra la app compañera si está instalada). No incrustar el bundle de XeniOS dentro de Texel.
6. Sólo después de validar el build y el runtime, evaluar si existe una interfaz pública de motor que permita una integración más profunda.

## Criterios de aceptación

- La compilación de XeniOS no modifica el workflow ni el IPA de Texel.
- CI fija el commit upstream y conserva la licencia y atribución BSD-3-Clause.
- El IPA contiene la app iOS XeniOS y supera la comprobación estructural del ZIP.
- No se declara que funciona en el iPhone hasta probar instalación, apertura y al menos un título legal aportado por el usuario.
