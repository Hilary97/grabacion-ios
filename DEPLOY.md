# Renovar la app en el iPhone (7 días)

La app se firma con una cuenta gratuita de Apple: el permiso vence a los **7 días** y después la app
no abre. `tools/refresh-signing.sh` pide uno nuevo, compila e instala. Es el mismo script de
`notas-ios`; ahí está explicado en detalle (`notas-ios/DEPLOY.md`).

## Automático

Un LaunchAgent lo corre todos los días a las **10:00** y al iniciar sesión en la Mac. Solo actúa cuando
quedan 2 días o menos. El día anterior llega un aviso al teléfono.


En esta Mac las tres apps (**Notas**, **Cambio** y **Grabación USB**) se encadenan desde el agente
`com.hilary.deploys.refresh` (`~/Library/Application Support/Deploy/refresh-all.sh`): arranca a las
**10:00** y cada script empieza cuando termina el anterior, en el orden Notas → Cambio → Grabación USB,
así no compilan ni instalan a la vez en el mismo iPhone. El agente propio de esta app no está cargado.
Cada app manda sus avisos a su propio tema de ntfy (`~/Library/Application Support/<App>/notify.conf`),
y el aviso de éxito dice cuándo se corre de nuevo.

Para que funcione sin vos: Mac **despierta**, iPhone **desbloqueado** y los dos en la misma red. Si no se
puede, avisa y vuelve a probar al día siguiente.

**No corta una grabación.** Instalar cierra la app, así que antes mira si alguna toma o video está
creciendo, o si hay una transmisión en vivo. Si es así, espera; si no termina en un par de minutos, lo deja para el día siguiente. Una
grabación en pausa por una llamada no crece y no se detecta. Si no puede saberlo, no instala (salvo con `--force`).

Instalar o reinstalar el LaunchAgent:

```bash
cp tools/com.hilary.grabacion.refresh.plist ~/Library/LaunchAgents/
launchctl bootout gui/$(id -u)/com.hilary.grabacion.refresh 2>/dev/null
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.hilary.grabacion.refresh.plist
```

Instala lo que haya en esta carpeta en ese momento: no dejes cambios a medio hacer cerca de la fecha.

## A mano

```bash
tools/refresh-signing.sh          # renueva solo si corresponde
tools/refresh-signing.sh --force  # renueva ahora
```

## Estado y avisos

```bash
tail -5 .build-device/logs/refresh.log           # última corrida
date -r $(cut -d' ' -f1 .build-device/refresh-state)   # hasta cuándo está firmada
```

Los avisos usan `~/Library/Application Support/Grabacion/notify.conf`, con un tema de ntfy propio de esta
app: cada app tiene el suyo (Notas, Cambio y Grabación USB), así se sabe cuál se está renovando.

Si dice que Xcode no tiene cuenta: **Xcode → Settings → Accounts**, agregá el Apple ID y corré el script
con `--force`.

Tests: `tools/tests/refresh-signing.test.sh` (no tocan el iPhone ni los perfiles reales).
