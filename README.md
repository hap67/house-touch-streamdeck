# House Touch for Stream Deck

A plugin for Elgato's Stream Deck app on the Mac that puts the devices, action groups and variables of an [Indigo](https://www.indigodomo.com) home automation server on keys and dials. It works with any Stream Deck, including the Virtual Stream Deck.

It talks straight to Indigo. Nothing else is needed on the Indigo server.

House Touch is not made by, or affiliated with, Perceptive Automation (the makers of Indigo) or Elgato.

## What you need

- A Mac with macOS 26 or later (Apple silicon or Intel).
- The Stream Deck app 7.1 or later (7.3 for a Stream Deck + XL).
- An Indigo server with API keys switched on, and an API key for it.

## Installing

1. Download the **.streamDeckPlugin** file from the latest release on this repository's Releases page.
2. Double-click it, and confirm in the Stream Deck app. The file is signed and notarized by Apple.
3. Drag **Indigo Control** (under House Touch) onto a key. Type the **Address** of the Indigo Mac (for example `indigo-mac.local` or `192.168.1.20`) and the **API key**, and click **Connect**.
4. The same panel then shows that key's settings: choose a Device, an Action Group or a Variable.

The connection is asked for once. Every key and dial after that shows only its own settings. If macOS asks whether Stream Deck may find devices on the local network, choose Allow.

A newer version is installed the same way. Your keys and the connection stay.

## What a key can do

| This key | When pressed | Lit |
|---|---|---|
| **A light, switch or outlet** | Toggle, Turn On, Turn Off. A dimmer also: Set the Brightness, Brighter, Dimmer | While it is on |
| **A fan** | The same, and where it has speeds: each speed, or Next Speed | The same; a speed's key at that speed |
| **A shade** | Up or Down (the opposite of now), Up, Down | While it is up |
| **A lock or garage door** | The opposite, or only one of the two. Always asks for a second press | While locked, or open |
| **A sensor** | Nothing is ever sent. A press shows its next reading | Never |
| **An action group** | Runs it | When you say so, under "Lit when" |
| **A variable** | Sets it to a value, or switches between two | While it has the value |

- **Lit** is the whole key blue with a white border. Otherwise it is dark gray. Red means a problem. Nothing is green, so the keys read well for color-blind people.
- **Several devices on one key** switch together.
- **Action groups** that might unlock or open something can be set to ask for a second press: "Before running" in the key's settings. With the setting left on Automatic, a group whose name mentions a lock, door, garage or gate asks.
- **Icons** can be chosen from a short list that fits the key, or from the whole library.

## Dials

- **Lights and fans:** turning changes the brightness or speed at once, and a press is the key's press. Or choose **On a dial › Turn to choose, press to set**.
- **Shades:** turning only chooses a height, in steps of 5%, shown as "Press: 40%". Pressing the dial sends it. Nothing moves while you turn, and a choice is forgotten after 10 seconds.
- **Sensors:** turning steps through the readings.

## Building it yourself

You need Xcode's command line tools (Swift 6). In this folder:

```
scripts/build-stream-deck.sh
```

It makes `build/Stream Deck/House Touch.streamDeckPlugin`, for the Mac that built it, and a folder `To Sign`. A copy for other Macs has to be signed with a Developer ID certificate and notarized: run `./sign-stream-deck.sh` in `To Sign` on a Mac with that certificate (`--help` lists its options).

Tests: `swift test` in `StreamDeck`, and in `Packages/IndigoHomeCore` for the shared code. The plugin is built on `IndigoHomeCore`, the shared code of the House Touch apps, which is why it is here too. There is no third-party code. Comments in the code sometimes name design notes (`Docs/…`, `BACKLOG.md`) of the main House Touch project, which aren't published here.

## License

MIT; see [LICENSE](LICENSE).
