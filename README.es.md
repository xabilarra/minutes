<div align="center">

<img src="docs/images/icon.png" width="112" alt="Icono de Minutes">

# Minutes

**Graba tus videollamadas sin bots. Y obtén transcripciones que tus agentes de IA pueden leer.**

[![English](https://img.shields.io/badge/README-English-6B40BF?style=flat-square)](README.md)
[![Español](https://img.shields.io/badge/README-Español-C2185B?style=flat-square)](README.es.md)

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?style=for-the-badge&logo=apple&logoColor=white)](#-requisitos)
[![Swift 6.2](https://img.shields.io/badge/Swift-6.2-F05138?style=for-the-badge&logo=swift&logoColor=white)](Package.swift)
[![Licencia: MIT](https://img.shields.io/badge/Licencia-MIT-6B40BF?style=for-the-badge)](LICENSE)

<img src="docs/images/hero-es.jpg" alt="La ventana de Minutes y la pastilla flotante de grabación" width="100%">

</div>

Minutes es una app nativa y diminuta para la barra de menús de macOS. Detecta cuándo empieza una llamada, la graba **sin entrar en la reunión**, la transcribe en tu Mac al colgar y te lo deja todo en tu Mac como archivos normales: vídeo, dos pistas de audio y una transcripción en Markdown lista para pegar en tu agente de IA.

## ⚡ Empieza en un minuto

```bash
git clone https://github.com/xabilarra/minutes.git
cd minutes
scripts/build-app.sh --install
open /Applications/Minutes.app
```

1. Concede **Micrófono**, **Grabación de pantalla y audio del sistema** y **Audio del sistema** desde la ventana de Minutes.
2. Deja **Motor de transcripción → Local (Parakeet V3)**. La primera transcripción necesita internet para descargar el modelo una sola vez.
3. Entra en una llamada. Minutes empieza a grabar solo.

## ✨ Qué hace

| | |
|---|---|
| 🎙️ **Arranca solo** | Detecta Zoom, Teams, Slack, Webex, FaceTime, WhatsApp, Discord, y Google Meet / Teams / Zoom / Whereby / Jitsi en el navegador. Sin bots ni invitaciones: nadie entra en la llamada. |
| 🎧 **Dos pistas limpias** | Tu micrófono (**Yo**) y los demás participantes (**Ellos**) se graban por separado con un *process tap* de Core Audio, así la transcripción sabe quién dijo qué. |
| 🖥️ **Vídeo nítido** | La pantalla que estás mirando, empezando por la de la reunión (sigue grabando aunque cierres y vuelvas a abrir la reunión), la ventana que estás mirando, solo la ventana de la reunión o la pantalla completa, a resolución nativa hasta 2560 px, HEVC por hardware, unos 0,5 GB por hora. |
| 📋 **Listo para tu agente** | Transcripciones en Markdown y JSON con marcas de tiempo alineadas con el vídeo. Al colgar, un clic para copiar el texto o la ruta del archivo. |
| 🧹 **Transcripciones limpias** | Se saltan los silencios y se quita de tus líneas el eco de tus altavoces. Los nombres que añadas al **Vocabulario** salen bien escritos. |
| 🔒 **Local por defecto** | FluidAudio ejecuta Parakeet V3 en tu Mac. Sin Python, suscripciones ni cuotas de transcripción. |
| 🪶 **Ligerísimo** | App nativa en SwiftUI. La captura y la compresión usan los frameworks de macOS y el chip multimedia. |
| 🌍 **Bilingüe** | Interfaz en español e inglés. Detección automática del idioma. |

## 🟣 La pastilla flotante

Minutes muestra una pequeña pastilla bajo la barra de menús. Se ve encima de las reuniones a pantalla completa y nunca le quita el foco a la llamada.

<table>
  <tr>
    <td align="center"><img src="docs/images/pill-recording-es.png" alt="Grabando" width="300"><br><sub><b>Durante la llamada</b>: tiempo y botón Detener</sub></td>
    <td align="center"><img src="docs/images/pill-ending-es.png" alt="¿Has colgado?" width="300"><br><sub><b>Al colgar</b>: se detiene en 45 s, o ya</sub></td>
  </tr>
  <tr>
    <td align="center" colspan="2"><img src="docs/images/pill-ready-es.png" alt="Transcripción lista" width="460"><br><sub><b>Transcripción lista</b>: cópiala directa a tu agente</sub></td>
  </tr>
</table>

## 🧠 Cómo funciona

```mermaid
flowchart LR
    A["📞 Una app de reuniones<br/>coge el micrófono"] -->|3 s| B["⏺️ Grabando<br/>micro · audio del sistema · vídeo"]
    B -->|"la app suelta el micro · 45 s"| C["💾 Guardado en local<br/>yo.m4a · ellos.m4a · video.mp4"]
    C --> D["✍️ Parakeet V3 local<br/>o Groq opcional"]
    D --> E["📄 transcripcion.md<br/>transcripcion.json"]
    E --> F["📋 Copiar texto o ruta<br/>→ tu agente de IA"]
```

- **Detección**: cada segundo consulta a Core Audio qué procesos usan la entrada de audio y los compara con las apps de reuniones conocidas. Las pestañas del navegador solo cuentan si el título de la ventana parece una reunión.
- **Audio**: un *process tap* global y privado graba el audio del sistema, y `AVAudioEngine` graba el micrófono; ambos en mono a 16 kHz, alineados con el reloj del sistema.
- **Vídeo**: ScreenCaptureKit y `AVAssetWriter` (HEVC), escrito como película fragmentada que sobrevive a un cierre inesperado y convertida a MP4 al final. Las ventanas de Minutes nunca salen en el vídeo.
- **Transcripción**: Minutes procesa cada pista por separado, omite los silencios largos y restaura los tiempos originales. Ambos motores conservan las etiquetas Yo/Ellos y aplican tu vocabulario en el Mac.

**Groq es opcional.** Antes de grabar, elige **Motor de transcripción → Groq (envía audio a la nube)** y añade tu [clave de API](https://console.groq.com/keys) al Llavero. Groq recibe fragmentos de audio de ambas pistas. Puedes elegir el idioma de Whisper; se aplican las tarifas y los límites de Groq.

## 📁 Qué obtienes

```text
~/Reuniones/2026-10-20 10.30 Weekly sync (Google Meet)/
├── video.mp4            pantalla activa, ventana activa, de la reunión o pantalla
├── yo.m4a               tu micrófono
├── ellos.m4a            los demás participantes
├── transcripcion.md     lista para pegar en un agente
├── transcripcion.json   segmentos con inicio y fin exactos y quién habla
└── meta.json            app, título, inicio y fin, duración, desfase del vídeo, estado
```

```markdown
# Weekly sync — 2026-10-20 10:30

- App: Google Meet
- Duración: 00:42:13
- Vídeo: video.mp4 (desfase +0.4 s)
- Audio: yo.m4a (Yo), ellos.m4a (Ellos)

## Transcripción

[00:00:03] Ellos: ¡Buenos días! ¿Empezamos con el presupuesto?
[00:00:07] Yo: Sí, te comparto la hoja ahora.
```

Los vídeos van a la Papelera pasado el tiempo que elijas (7, 30, 90 días o nunca); el audio y las transcripciones se conservan.

## 📋 Requisitos

- macOS 15 o posterior
- Xcode con Swift 6.2 o posterior para compilar

## 🛠️ Instalación

`scripts/build-app.sh --install` compila una versión release, la firma y copia `Minutes.app` a `/Applications`.

Firma con tu certificado **Apple Development** si lo tienes (es gratis: Xcode → Ajustes → Cuentas → Gestionar certificados). macOS asocia los permisos de privacidad a la firma, así que con certificado los recuerda entre compilaciones. Sin él, la app se firma *ad hoc* y macOS vuelve a pedir los permisos tras cada compilación.

Activa **Abrir al iniciar sesión** en el menú: Minutes arranca al entrar en el Mac y, si se cierra por un fallo, macOS lo vuelve a abrir solo. Si lo cierras tú con Salir, se queda cerrado.

Minutes vive en la barra de menús (icono de onda). En Macs con muchos iconos puede quedar oculto tras el notch; al abrir Minutes otra vez siempre vuelve su ventana. Usa cascos cuando puedas para que la pista "Yo" salga más limpia.

## 🔒 Privacidad y uso responsable

- En modo local, Minutes no envía audio ni cambia a Groq si hay un error. Elegir Groq o guardar una clave no envía reuniones locales pendientes o fallidas.
- Las leyes sobre grabaciones cambian de un país a otro: en algunos sitios **todos los participantes deben dar su consentimiento**. Minutes no se anuncia en la llamada, así que avisa de que estás grabando.

## 🚧 Limitaciones

- Solo macOS. El modelo se conserva en `~/Library/Application Support/Minutes/Models/`.
- Distingue entre "tú" y "los demás"; no identifica nombres concretos.
- Los nombres de carpetas y archivos están en español.

## 👩‍💻 Desarrollo

```bash
swift test                               # tests: lógica del núcleo y cola de transcripción
scripts/build-app.sh                     # compila y firma en build/Minutes.app
scripts/check-localizations.sh           # cada texto en español tiene traducción al inglés
scripts/capture-screenshots.sh           # capturas del README con el modo demostración
swift scripts/make-readme-images.swift   # imágenes de cabecera del README
swift scripts/make-icon.swift            # Resources/AppIcon.icns
```

Módulos: `MinutesCore` (lógica pura), `MinutesCapture` (Core Audio, AVFoundation, ScreenCaptureKit) y `Minutes` (la app). Los textos de la interfaz están en español en el código; `Resources/en.lproj` tiene las traducciones al inglés.

Para una prueba de principio a fin, cierra Minutes y ejecuta `open build/Minutes.app --args --smoke-test 20`: graba la app que tengas delante durante 20 segundos, la transcribe y se cierra. Registros: `log show --last 10m --predicate 'subsystem == "io.github.xabilarra.Minutes"'`.

## 💜 Hecho con Gentle AI

Minutes se ha diseñado, construido, revisado y probado con [Gentle AI](https://github.com/Gentleman-Programming/gentle-ai), que configura los agentes de programación con IA con memoria persistente, Organic-Driven Development y revisión de código acotada.

<a href="https://github.com/Gentleman-Programming/gentle-ai">
  <img width="220" src="https://raw.githubusercontent.com/Gentleman-Programming/gentle-ai/main/docs/assets/brand/built-with-gentle-ai.png" alt="Built with Gentle-AI" />
</a>

## 📄 Licencia

[MIT](LICENSE) © Xabi Larrañaga. Si Minutes te quita un bot de tus llamadas, una ⭐ ayuda.
