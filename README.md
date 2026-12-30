# Grabación USB para iPhone

App nativa en SwiftUI que graba en WAV la salida USB de una consola. Hermana de la app de Android y
de la versión web, que viven en `~/Apps-web/app-grabacion`.

- Pide a iOS la entrada USB y comprueba cuál quedó abierta. **Nunca pasa sola al micrófono.**
- Con la entrada conectada la pantalla es un **visor**: la onda de los últimos 30 s (o la cámara),
  el medidor de lo que sale, el estado con el tiempo y la prueba de que se está guardando o
  enviando. Abajo, siempre a mano, el nivel, la ganancia y el botón principal. Se usa vertical u
  horizontal. Ver [La pantalla](#la-pantalla).
- Medidores de consola y de grabación, ganancia de −12 a +36 dB, ajuste automático y limitador.
- La toma sigue hasta tocar **Detener**, también con la pantalla bloqueada o con otra app adelante.
- Una llamada pausa la toma y después continúa en el mismo archivo.
- Modo **Video**: graba 1080p a 30 fps con la cámara y el audio de la consola, ya con ganancia y
  limitador, y lo guarda en Fotos. Necesita la pantalla prendida y la app adelante: al salir,
  bloquear, recibir una llamada o perder la consola, el video se cierra y se guarda hasta ahí.
  Solo el modo **Audio** graba en segundo plano.
- Modo **En vivo**: transmite por RTMPS (Facebook u otro servidor) la cámara con el audio de la
  consola, ya con ganancia y limitador. Ver [Transmitir](#transmitir).

## La pantalla

- Arriba: **Listo**, **Grabando**, **En vivo**, **Conectando**, **Reconectando** o **En pausa**, y a la
  derecha los MB ya escritos y el lugar que queda, o cómo va internet y cuánto se está enviando.
- **Ajustar nivel**, **Controles** (también tocando el valor de la ganancia: medidores de consola y
  grabación, ganancia fina, limitador, Desconectar), **Grabaciones**, el último video y la **Transmisión**
  están a un toque antes de empezar. El engranaje abre Ajustes.
- Los avisos aparecen solos sobre el nivel.
- Mientras se graba video o se transmite, la pantalla no gira: la orientación queda fija al empezar.
- Sin nada conectado se ve cómo conectar la consola y lo que quedó de antes.

## Transmitir

1. En facebook.com/live/producer elegí **Software de streaming**.
2. En la configuración avanzada activá la clave persistente y copiala.
3. En la app: **En vivo** → **Pegar** (también sirve la dirección completa con la clave).
4. Elegí 720p (3 Mbps) o 1080p (5 Mbps), conectá la consola y tocá **Transmitir**.
5. Si Facebook no sale al aire solo, confirmalo ahí. La primera vez, con privacidad **Solo yo**.

Para no pasar por Facebook en cada vivo: conectá tu perfil una vez en restream.io, tocá
**Usar Restream** y pegá su clave. El vivo sale solo.

Facebook puede pedir una cuenta de 60 días y 100 seguidores, y corta a las 8 horas.

- La clave queda en el Llavero, solo en este iPhone. No se guarda en ningún otro lado.
- Vertical u horizontal queda fijo al empezar, según cómo tengas el teléfono.
- Con conexión floja baja la calidad y después pierde imagen antes que audio.
- Si se corta la red reintenta durante 2 minutos. **Terminar** corta siempre al instante.
- Si salís de la app la imagen se congela; si se va la consola o entra una llamada sale silencio.
  La transmisión sigue, pero dejá la app adelante: iOS puede suspenderla.

## Probar con la consola

1. Encendé la consola y conectá su USB-B al USB-C del iPhone.
2. Abrí la app y leé el mensaje de arriba:

| Mensaje | Qué significa |
| --- | --- |
| Consola detectada | iOS la ofrece como entrada. Tocá **Conectar**, que lleva su nombre. |
| Está conectada, pero no manda audio | iOS solo la ve como salida: falta activar la salida USB en la consola. |
| El iPhone no ve ninguna entrada USB | Cable, alimentación, o la consola no es class compliant. |

iOS no deja que las apps lean el bus USB, así que no puede distinguir entre esas últimas causas.

## Compilar

Necesita Xcode y [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
swift test --package-path GrabacionKit   # lógica, sin iPhone
xcodegen                                 # regenera Grabacion.xcodeproj desde project.yml
open Grabacion.xcodeproj                 # elegí tu iPhone y Run
```

Con una cuenta de Apple gratuita la app vence a los 7 días. Un script la renueva solo: [DEPLOY.md](DEPLOY.md).

## Código

| Archivo | Responsabilidad |
| --- | --- |
| `GrabacionKit/` | Medición, ganancia, limitador, WAV, diagnóstico y textos. Sin UI ni AVFoundation |
| `Grabacion/Capture.swift` | Sesión de audio, entrada elegida, verificación de ruta y escritura de la toma |
| `Grabacion/RecorderModel.swift` | Estado, llamadas, desconexiones, segundo plano y lista de tomas |
| `Grabacion/Camera.swift`, `VideoRecorder.swift`, `VideoModel.swift` | Cámara, archivo de video y guardado en Fotos |
| `Grabacion/Live.swift`, `LiveModel.swift` | Transmisión (con [HaishinKit](https://github.com/HaishinKit/HaishinKit.swift) 2.3.3), reconexión y clave |
| `Grabacion/RecorderView.swift`, `ViewfinderView.swift`, `Orientation.swift`, `LiveViews.swift`, `SettingsView.swift`, `Theme.swift` | Pantallas |

## Límites

- De una consola multicanal graba solo los canales 1 y 2.
- WAV admite hasta 4 GB: unas 6 h en 16-bit y 4 h en 24-bit, estéreo a 48 kHz.
- Las tomas de audio quedan en **Grabaciones** hasta que las borres. Están dentro de la app y sin copia
  de seguridad: si la desinstalás se pierden, así que guardá o compartí las que te importen.
- **Cambiar nombre** renombra el archivo: las copias que guardes o compartas después llevan ese nombre.
- Cerrar la app desde el selector termina la toma. Queda guardada y aparece al volver a abrir.
- El video no tiene límite de duración salvo el espacio libre. La orientación queda fija al empezar.
- Si la app se cierra mientras graba video, se pierden a lo sumo los últimos segundos.
- Solo se conserva el último video: guardalo en Fotos o compartilo antes de grabar otro.
