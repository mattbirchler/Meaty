# Meaty

A free, open source iPhone app for the original MEATER, MEATER Plus and TempSpike wireless meat thermometers (sold as ThermoPro and TempPro). It shows how hot your meat is, how far it has to go, and sounds an alarm when it's done.

No account, no cloud, no pairing. It reads the thermometer over Bluetooth and that's it.

![Meaty on an iPhone: ready to cook, nearly done with the chart, target reached, and dark mode](Screenshots/hero.png)

It works on the iPhone Duo too. I made Meaty because the official app doesn't support the Duo at all.

![Meaty on the iPhone Duo's outer screen, showing the same four states](Screenshots/duo.png)

## What it does

- Shows live meat and ambient temperature, plus the probe's battery.
- Sounds an alarm at your target temperature, even with the silent switch on.
- Warns you if no reading has come in for 5 minutes.
- Puts the temperature on your Lock Screen and in the Dynamic Island.
- Charts the whole cook.
- Has widgets for the Home Screen and Lock Screen.

Once a cook is going, you can keep an eye on it without opening the app.

![Meaty's Live Activity on the Lock Screen and in the Dynamic Island](Screenshots/live-activity.png)

## Install it

Meaty isn't on the App Store, so you build it yourself. You need a Mac with Xcode 26 or later and an iPhone on iOS 26 or later.

1. Download this project and open `Meaty.xcodeproj`.
2. Click Meaty at the top of the sidebar, then pick your own team under Signing & Capabilities for both `Meaty` and `MeatyWidgets`.
3. Plug in your iPhone, choose it at the top of the window, and press Run.
4. Close the MEATER or TempPro app, take the probe out of its charger and allow Bluetooth.

Meaty finds the thermometer by itself. If it doesn't, pick it in Settings > Nearby Devices.

## Using a MEATER

Keep the charger near the probe. With MEATER Plus, the probe and its charger can both appear in Nearby Devices. Meaty prefers **MEATER+** for extended range. **MEATER** connects directly to the probe over a shorter distance.

If Meaty has saved a different thermometer, open Settings > Nearby Devices, tap the one you want, then tap **Use This Device**. Give the charger a few seconds to find the probe. The battery indicator appears when the first valid battery level arrives.

This fork supports the original MEATER Bluetooth format. MEATER Pro, 2 Plus and Wi-Fi bases are outside its scope. Check the temperatures against a trusted thermometer before relying on alerts.

## Good to know

- Alerts are immediate while the app is open, which is why it keeps the screen on during a cook. With the screen dark, iOS can hold readings back for minutes.
- TempSpike reports whole °C, so the display moves in steps of about 2 °F. MEATER readings retain fractions internally.
- It follows 1 probe at a time. On a twin unit, pick which one in Settings.
- It can't set the alarm on the booster itself. Nobody seems to have worked out that part of the protocol.

There's a lot more detail in the [technical notes](TECHNICAL.md), including how alerts and widgets behave and what to check with a real thermometer.

## Credits

The TempSpike frame layouts, battery curve and captured test frames come from [thermopro-ble](https://github.com/Bluetooth-Devices/thermopro-ble). The MEATER reader uses the Bluetooth protocol documented by [meaterble](https://github.com/nathanfaber/meaterble) and [homeassistant-meater](https://github.com/Emkraan/homeassistant-meater). See `THIRD_PARTY_NOTICES.md`. The app isn't affiliated with MEATER, ThermoPro or TempPro.

## License

MIT. See `LICENSE`. The parts ported from other projects keep their own MIT notices, in `THIRD_PARTY_NOTICES.md`.
