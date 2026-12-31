# Shift42

A minimal gear shifter for FTMS smart trainers. Open the app, it connects to
your trainer over Bluetooth, and you shift 24 virtual gears with two huge
buttons. No account, no subscription, no workout platform — just shifting.

Built for a Wahoo KICKR CORE 2 with a Zwift Cog (single sprocket, so the
resistance *is* the gear), but any trainer speaking the Bluetooth Fitness
Machine Service (FTMS) should work.

## Features

- **Gears mode** (priority): 24 virtual gears via FTMS simulation mode.
  Gear 12 is flat (0 % grade); each step changes the grade by an adjustable
  amount (default 0.7 % per gear, set in Settings). Power comes from your
  cadence, like shifting on a real bike.
- **ERG mode**: set a target power in watts; the trainer holds it.
- Live power and cadence from the trainer, plus a virtual road speed
  calculated from power and rider weight (Settings) on a flat road, like
  Zwift: the gear is resistance, not terrain, so shifting changes the
  speed only through the watts you produce, and 0 W means standstill.
  The trainer's flywheel speed does not react to virtual gear changes,
  so it is not shown.
- Session distance and ride time, integrated from the virtual speed;
  long-press the data panel (or use Settings) to reset them.
- Mode switch (Gears/ERG) and a "Resistance off" button for a near-free
  spin live at the top of Settings; shifting re-engages. Under the gear
  number, an orange power line shows the last minute of smoothed watts.
- Remembers your trainer, mode, gear, target watts and difficulty.
  With two trainers, "Switch trainer" lets you pick the other one, and
  each trainer can get its own name in Settings (e.g. "Basement")
  instead of its Bluetooth name.
- Screen stays awake while connected.

Not affiliated with Wahoo or Zwift. Zwift Click support is planned; V1 shifts
via touchscreen.

## How it talks to the trainer

FTMS (service `0x1826`): subscribe to Indoor Bike Data (`0x2AD2`) and Control
Point (`0x2AD9`) indications, request control (opcode `0x00`), start
(`0x07`), then send simulation parameters (`0x11`) for gears or target power
(`0x05`) for ERG. Every command waits for the trainer's indication response;
see `lib/ftms.dart`.

Close other apps that control the trainer (Zwift, Wahoo app) before riding —
only one app can hold FTMS control at a time.

## Building

One Flutter codebase for Android and iOS. Binary files (Gradle wrapper jar,
app icons) are not committed; regenerate them once after cloning:

```sh
dart run tool/bootstrap.dart
flutter pub get
```

Android (debug APK):

```sh
flutter build apk --debug
# build/app/outputs/flutter-apk/app-debug.apk
```

iOS: open `ios/Runner.xcworkspace` in Xcode, select your team under
Signing & Capabilities, connect your iPhone and press Run. Bluetooth needs a
real device; the simulator has no trainer to talk to.

Tests (FTMS encoding/parsing, no hardware needed):

```sh
flutter analyze
flutter test
```

## Privacy

Shift42 collects no data; everything stays on your device. See [PRIVACY.md](PRIVACY.md).

## License

All rights reserved.
