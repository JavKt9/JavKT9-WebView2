# JavKT9 Update Manager — fase 1 (experimental)

El actualizador heredado de GCstar está deshabilitado. El módulo
`GCJavUpdateManager.pm` añade únicamente una comprobación manual de metadatos
de versiones estables de JavKT9. No modifica la instalación ni los perfiles,
no descarga activos de releases, no instala paquetes, no abre enlaces y no
ejecuta comprobaciones automáticas.

## Contrato local

El llamador debe suministrar el canal de distribución y la versión de
aplicación desde una fuente local fiable. La integración automática con el
lanzador, los metadatos de empaquetado y el menú de JavKT9 sigue pendiente.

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

## Pendiente antes de distribuir un actualizador

1. Validar este módulo en el runtime Perl real de Windows.
2. Establecer identidad de canal y versión de aplicación durante el empaquetado.
3. Añadir comprobación manual en la interfaz sin bloquear el hilo principal.
4. Diseñar y verificar el sistema de confianza para paquetes completos
   de GitHub: firma y editor esperados, integridad, versión, canal,
   compatibilidad y recuperación. No instalar automáticamente ni sobrescribir
   componentes de una instalación MSIX.
5. Mantener la distribución Store independiente.

Referencias:
- https://docs.github.com/en/rest/releases/releases#get-the-latest-release
- https://learn.microsoft.com/windows/apps/package-and-deploy/publish-first-app
