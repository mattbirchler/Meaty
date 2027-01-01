# Technical notes

The details behind Meaty, for anyone building it or changing it. The short version is in the [README](README.md).

## Signing

The project is set to my team. To build it yourself, set your own team on both targets, `Meaty` and `MeatyWidgets`. The widgets get their data through the App Group `group.birchtree.Meaty`. If your team can't use that name, change it in both files in `Config` that end in `.entitlements`, and in `CookSnapshot.swift`.

## Finding the thermometer

TempSpike devices are recognized by the TP96 or TP97 name prefix or their advertised service. For manual selection, open Settings > Nearby Devices, find the thermometer by signal strength, and tap Use This Device.

### Original MEATER and MEATER Plus

The probe advertises as **MEATER** and its Bluetooth repeater as **MEATER+**. The two have separate Core Bluetooth identifiers. Meaty waits one discovery interval to give the repeater a chance to advertise, then tries the repeater first. Automatic selection saves an identifier only after a valid reading. A manual selection can start a connection before any reading arrives. An unnamed Apption Labs advertisement without the service is a manual candidate only.

The advertisement identifies a device. Temperatures and battery levels arrive over GATT. The service and characteristic UUIDs live in `MeaterProbe.swift`. Meaty subscribes to updates and also reads the characteristics when available. A saved connection is requested again on disconnect. These operations need no pairing, cloud credentials or writes to the probe.

The temperature value contains three little-endian words for the tip, ambient sensor and offset. Some firmware sends a fourth word, which Meaty ignores. Ambient correction is applied before converting to Celsius. The two-byte battery value is in tenths of a full charge. A battery event, an empty temperature from a reconnecting charger or an invalid frame never advances the reading time, chart, alarm or watchdog.

The hardware check covered an iPhone reading a MEATER Plus probe directly and through its charger, a hand-warmed tip, and docking and undocking the probe. Both connections sent eight-byte temperature values. The six-byte format is covered by tests. For a new firmware version, compare measurements with an independent thermometer and check background delivery during a cook. The Plus charger may take several seconds to resume relaying data.

Protocol references include the [original capture and calculation](https://github.com/nathanfaber/meaterble), [MEATER Bluetooth integration](https://github.com/Emkraan/homeassistant-meater) and [MEATER Plus connection guide](https://support.meater.com/hc/en-us/articles/37169850963227-Probe-to-Charger-Connection-MEATER-Plus).

### Simulator

The Simulator has no Bluetooth. In debug builds, Settings > Start Simulated Cook plays a made-up roast that reaches 165 °F in about two minutes. Debug builds also accept `-demo <state>` at launch (searching, ready, early, midway, almost, done, lost, target, settings) to show one moment of a made-up cook for screenshots, and `-demoChart YES` to open on the chart.

## How alerts behave

| iPhone | What happens |
| --- | --- |
| App open | Immediate. |
| In another app, or Lock Screen lit | Immediate, as long as the Live Activity is running. |
| Screen dark | Slow. Apple throttles scanning, and a reading can take minutes. |

Two things make up for the dark screen:

- **Keep Screen On While Cooking** is on by default. Leave the app open and alerts are immediate.
- Each reading reschedules a "No reading for 5 minutes" notification. iOS delivers it even if the app has been suspended or closed, so a lost signal doesn't pass silently.

This comes from Apple's [Core Bluetooth overview](https://developer.apple.com/documentation/corebluetooth), which gives apps with a Live Activity foreground scanning privileges from iOS 26, and from an [Apple engineer's answer](https://developer.apple.com/forums/thread/815189) that those privileges end when the screen turns off.

With a dark screen, iOS also reports each device only once per scan. For TempSpike broadcasts the app starts a new scan after each reading. MEATER uses connected characteristic notifications instead. iOS may suspend polling in the background, so keep the app open when timing matters.

A Live Activity lasts up to 8 hours. For a longer cook, open the app once in a while to start a new one.

## How widgets update

iOS limits how often a widget can refresh, so the widgets run behind the Live Activity. They update about every 30 seconds with the app open, and at most every 5 minutes in the background. Starting or ending a cook, changing the target and reaching it all show right away, as far as iOS allows.

Each widget except the round and inline Lock Screen ones shows the time of its reading. After 15 minutes without a new one, all of them mark it as old. For the live temperature, use the Live Activity.

## Check these first with the real thermometer

1. **Temperatures.** Compare with the TempPro app or a glass of ice water (32 °F).
2. **The TempPro app.** The thermometer stops broadcasting while an app is connected to it, so Meaty joins the connection instead. See whether readings continue after you quit TempPro.
3. **A dropped probe.** Put the probe out of range of the booster. If the booster keeps repeating the last temperature, the app can't tell, and would show an old number as live.
4. **The alarm.** Set the target just above room temperature, start a cook, turn on silent mode, and warm the probe in your hand. Try it with the app open, then from another app, then with the screen dark.
5. **The dark screen.** Start a cook, lock the iPhone for 15 minutes, then look at Settings > Reading Log. It lists each reading and whether it came in the background.

If the thermometer isn't recognized or a number looks wrong, use Copy Details on its Nearby Devices page. That has everything needed to fix the decoder.

## Limits

- TempSpike readings come in whole °C, so the display moves in steps of about 2 °F.
- MEATER Pro and 2 Plus use a different service and packet format. Meaty does not interpret those packets as original MEATER readings.
- The TempSpike Plus (TP972) has several sensors in the meat. The app shows the one at the tip.
- One probe at a time. On a twin unit, pick which one in Settings.

## Where things are

- `ProbeKit`: the decoder and the alarm rules, with tests. No Apple-only frameworks, apart from the Live Activity's data type. Run `swift test` in this folder.
- `Meaty/Model`: Bluetooth scanning, notifications, the Live Activity and the app's state.
- `Meaty/Views`: the screens.
- `Shared`: the icon's colors and gauge, used by both the app and the widgets.
- `MeatyWidgets`: the widgets, and the Live Activity's Lock Screen and Dynamic Island views.
