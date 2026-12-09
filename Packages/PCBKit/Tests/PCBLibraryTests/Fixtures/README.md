# KiCad library fixtures

The `.kicad_mod` files are unmodified copies of footprints from the official
[KiCad footprint library](https://gitlab.com/kicad/libraries/kicad-footprints),
and the `.kicad_sym` files and `.kicad_symdir` folders come from the official
[KiCad symbol library](https://gitlab.com/kicad/libraries/kicad-symbols). Both
are made by the KiCad Libraries team and contributors. They're used only as
test input for the footprint and symbol importers.

The KiCad libraries are licensed under
[CC-BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) with the
following exception:

> To the extent that the creation of electronic designs that use 'Licensed
> Material' can be considered to be 'Adapted Material', then the copyright
> holder waives article 3 of the license with respect to these designs and any
> generated files which use data provided as part of the 'Licensed Material'.

See the [KiCad library license](https://www.kicad.org/libraries/license/) for
the full terms.

| File | Source |
|---|---|
| `R_0603_1608Metric.kicad_mod` | `Resistor_SMD.pretty`, master |
| `SOT-23.kicad_mod` | `Package_TO_SOT_SMD.pretty`, master |
| `SOIC-8_3.9x4.9mm_P1.27mm.kicad_mod` | `Package_SO.pretty`, master |
| `PinHeader_1x04_P2.54mm_Vertical.kicad_mod` | `Connector_PinHeader_2.54mm.pretty`, master |
| `USB_C_Receptacle_GCT_USB4105-xx-A_16P_TopMnt_Horizontal.kicad_mod` | `Connector_USB.pretty`, master |
| `SW_PUSH_6mm.kicad_mod` | `Button_Switch_THT.pretty`, master |
| `MountingHole_3.2mm_M3.kicad_mod` | `MountingHole.pretty`, master |
| `Crystal_HC49-4H_Vertical.kicad_mod` | `Crystal.pretty`, master |
| `Crystal_HC49-4H_Vertical_KiCad5.kicad_mod` | `Crystal.pretty/Crystal_HC49-4H_Vertical.kicad_mod`, tag `5.1.12` (KiCad 5 format) |
| `SOT-89-3.kicad_mod` | `Package_TO_SOT_SMD.pretty`, tag `10.0.8` (custom thermal tab) |
| `SolderJumper-2_P1.3mm_Open_RoundedPad1.0x1.5mm.kicad_mod` | `Jumper.pretty`, tag `10.0.8` (custom rounded pads) |
| `D_SMA-SMB_Universal_Handsoldering.kicad_mod` | `Diode_SMD.pretty`, tag `10.0.8` (trapezoid pads) |
| `Texas_SWRA416_868MHz_915MHz.kicad_mod` | `RF_Antenna.pretty`, tag `10.0.8` (antenna with a trapezoid feed pad) |
| `ESP32-C3-WROOM-02.kicad_mod` | `RF_Module.pretty`, master (antenna keep-out rule area on every copper layer) |
| `RaspberryPi_Pico_Common_THT.kicad_mod` | `Module.pretty`, master (named antenna keep-out that allows parts, and a courtyard-layer rule area that allows everything) |
| `microSD_HC_Hirose_DM3AT-SF-PEJM5.kicad_mod` | `Connector_Card.pretty`, master (five front-copper keep-outs) |

The master copies were downloaded on 2026-10-29 and are in the KiCad 10 file
format (`version 20260206`).

## Symbols

The `.kicad_symdir` folders hold unmodified copies of single symbol files from
the symbol library's master branch, downloaded on 2026-10-29. Since KiCad 10
the library keeps each symbol in its own file inside a `<Library>.kicad_symdir`
folder; these are in the KiCad 10 format (`version 20251024`). Only the
symbols the tests need were copied:

| Folder | Symbols |
|---|---|
| `Amplifier_Operational.kicad_symdir` | `LM324` and its parent `LM2902` |
| `Connector.kicad_symdir` | `USB_C_Receptacle_USB2.0_16P` |
| `Device.kicad_symdir` | `R`, `C`, `C_Polarized`, `LED` |
| `Driver_Motor.kicad_symdir` | `TMC2208-LA` |
| `Interface_USB.kicad_symdir` | `CH340C` |
| `LED.kicad_symdir` | `WS2812B` |
| `MCU_RaspberryPi.kicad_symdir` | `RP2040` |
| `RF_Module.kicad_symdir` | `ESP32-C3-WROOM-02`, `ESP32-S3-WROOM-1` |
| `Regulator_Linear.kicad_symdir` | `AMS1117-3.3` and its parent `AP1117-15` |
| `Sensor.kicad_symdir` | `BME280` |
| `Transistor_FET.kicad_symdir` | `2N7002` and its parent `Q_NMOS_GSD` |
| `power.kicad_symdir` | `GND` |

The `*_KiCad6.kicad_sym` files are single-file libraries from tag `6.0.11` (KiCad
6 format, `version 20211014`), trimmed to a few symbols to keep them small.
Trimming removed whole top-level `(symbol …)` entries and nothing else: the
header and the remaining symbols are byte-for-byte copies of the original.

| File | Source | Symbols kept |
|---|---|---|
| `Regulator_Linear_KiCad6.kicad_sym` | `Regulator_Linear.kicad_sym` | `AP1117-15`, `AMS1117-3.3` |
| `Amplifier_Operational_KiCad6.kicad_sym` | `Amplifier_Operational.kicad_sym` | `LM2902`, `LM324` |
| `power_KiCad6.kicad_sym` | `power.kicad_sym` | `+3V3`, `GND` |
