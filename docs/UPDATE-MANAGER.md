# JavKT9 Update Manager — fases 1 a 3 (experimental)

El actualizador heredado de GCstar está deshabilitado. El módulo
`GCJavUpdateManager.pm` añade únicamente una comprobación manual de metadatos
de versiones estables de JavKT9. No modifica la instalación ni los perfiles,
no descarga activos de releases, no instala paquetes, no abre enlaces y no
ejecuta comprobaciones automáticas.

## Contrato local

El llamador debe suministrar el canal de distribución y la versión de
aplicación desde una fuente local fiable. La integración automática con el lanzador y los metadatos de empaquetado
sigue pendiente. La opción manual de Ayuda se implementa en fase 2 para
la copia experimental identificada por su marcador local.

- `github`: consultar la release estable marcada como última en el
  repositorio oficial, compararla numéricamente con la versión local y
  devolver el estado. No implica que exista un instalador firmado.
- `experimental`: la misma consulta, exclusivamente de referencia.
  Una release más nueva devuelve `reference_newer`, no una instrucción de
  actualización.
- `store`: devolver `store_managed` sin ninguna consulta a GitHub.
  Las actualizaciones MSIX de Microsoft Store se gestionan por su canal.
- Cualquier canal desconocido se rechaza sin consultar la red.

La versión del código upstream GCstar, la revisión de trabajo experimental
1000 y la versión técnica MSIX 1.0.999.0 no deben compararse con etiquetas
de releases de JavKT9 como si fueran el mismo esquema. En fase 1 se acepta
la versión de aplicación con tres o cuatro componentes numéricos y un
sufijo local opcional `-rc.N`.

## Fuente y seguridad

La única petición posible va a
`https://api.github.com/repos/JavKt9/JavKT9-WebView2/releases/latest`.
Se exige TLS con verificación de certificado y nombre de host, no se
siguen redirecciones, no se envían credenciales y la respuesta tiene
límites de tamaño y tiempo. Se rechazan borradores, prereleases, etiquetas
no reconocidas y respuestas inválidas. La URL de la página de release se
construye localmente a partir de la etiqueta validada; no se confía en
URLs de activos ni en texto remoto.

El endpoint latest excluye releases preliminares y borradores. No enumera
todos los tags ni garantiza ser la mayor versión numérica de todos los
releases existentes. HTTP 404 devuelve `stable_unavailable`, que también
puede significar repositorio inaccesible. No significa que el programa
esté actualizado. Errores HTTP o de red nunca producen una sugerencia de
actualización. No hay una opción de pre-release en esta fase.

## Fase 2: consulta manual en Ayuda

El menú carga el módulo opcional `GCJavUpdateUI.pm` sin impedir el arranque si falla. Se reconoce la
copia experimental por el marcador local `JavKT9-TestProfile.txt` con
valor `JavKT9-Experimental1000`, usando la versión base de aplicación
0.9.9.1-rc.1. Una ruta WindowsApps (incluida su ruta resuelta) siempre
bloquea la consulta. Fuera de WindowsApps, el marcador explícito de la
copia experimental tiene prioridad sobre un AppxManifest.xml residual
de un respaldo: un manifiesto por sí solo no demuestra que la copia
esté registrada como paquete. Un manifiesto sin marcador válido o una
identidad desconocida no ejecutan el worker. Este reconocimiento
experimental no sustituye la identificación real de paquete que deberá
aportar el lanzador antes de distribuir un sistema de actualización.

La consulta se realiza mediante un proceso Perl nativo de Windows
(`system(1, ...)` y `waitpid(..., WNOHANG)`) y un temporizador GLib.
No requiere añadir los ejecutables auxiliares GSpawn, ausentes del
entorno de pruebas. El resultado se escribe exclusivamente en un
directorio temporal privado y se lee después de recoger el proceso.
No se muestran enlaces proporcionados por el servidor. La ventana
puede cerrarse, la consulta se cancela y no se inicia otra hasta recoger
el proceso anterior. El límite de espera visual es aproximadamente
30 segundos con el bucle de eventos activo.

La prueba de proceso nativo en Windows fue satisfactoria. La prueba de
integración automatizada utiliza un worker real con datos sintéticos y
widgets GTK simulados. Sigue pendiente verificar el menú y la consulta
desde la aplicación real en Windows. No se ofrece instalación de versiones.

## Fase 3: notificación automática e icono en Ayuda

A petición del usuario, la edición experimental programa una sola consulta
silenciosa diez segundos después de construir el menú principal. El mismo
worker que utiliza la opción manual realiza la petición fuera del hilo GTK.
Si se realizó una consulta manual antes del temporizador, se omite la
automática; abrir Ayuda durante una consulta automática reutiliza ese worker.
Se cancela al cerrar la ventana principal. No hay consultas para identidades
desconocidas ni instalaciones de Store.

Solo una release estable más reciente que la versión base de referencia
produce una notificación. Se muestra su versión y se recomienda actualizar
mediante el canal oficial cuando exista el paquete correspondiente. No se
ofrecen descargas ni se modifican instalaciones. Si no hay actualización,
la versión local es más nueva o se produce un error, no aparece un popup
automático. El aviso se limita a una vez por sesión, no se guarda historial
de avisos entre arranques. La opción manual permanece disponible y utiliza
el icono nativo de refresco del tema GTK.

Esta notificación es experimental; para una distribución definitiva todavía
se necesita identificar la versión de aplicación y el canal real desde el
lanzador, y verificar los paquetes instalables antes de ofrecer una descarga.

## Pendiente antes de distribuir un actualizador

1. Validar el menú y el worker integrado en el runtime real de Windows.
2. Establecer identidad de canal y versión de aplicación durante el empaquetado.
3. Extender la interfaz a las distribuciones definitivas y revisar su accesibilidad.
4. Diseñar y verificar el sistema de confianza para paquetes completos
   de GitHub: firma y editor esperados, integridad, versión, canal,
   compatibilidad y recuperación. No instalar automáticamente ni sobrescribir
   componentes de una instalación MSIX.
5. Mantener la distribución Store independiente.

Referencias:
- https://docs.github.com/en/rest/releases/releases#get-the-latest-release
- https://learn.microsoft.com/windows/apps/package-and-deploy/publish-first-app
