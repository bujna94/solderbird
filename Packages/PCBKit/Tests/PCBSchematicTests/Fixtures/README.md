# KiCad symbol fixtures

The `.kicad_symdir` folders hold unmodified copies of single symbol files from
the official [KiCad symbol library](https://gitlab.com/kicad/libraries/kicad-symbols),
made by the KiCad Libraries team and contributors, in the KiCad 10 format
(`version 20251024`). They're used only as test input for the schematic
generator.

The KiCad libraries are licensed under
[CC-BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) with the
following exception:

> To the extent that the creation of electronic designs that use 'Licensed
> Material' can be considered to be 'Adapted Material', then the copyright
> holder waives article 3 of the license with respect to these designs and any
> generated files which use data provided as part of the 'Licensed Material'.

See the [KiCad library license](https://www.kicad.org/libraries/license/) for
the full terms.

| Folder | Symbols | Source |
|---|---|---|
| `Amplifier_Operational.kicad_symdir` | `LM324` and its parent `LM2902` | copied from `PCBLibraryTests/Fixtures` |
| `Connector.kicad_symdir` | `USB_C_Receptacle_USB2.0_16P` | copied from `PCBLibraryTests/Fixtures` |
| `Device.kicad_symdir` | `R`, `C`, `LED` | copied from `PCBLibraryTests/Fixtures` |
| `Regulator_Linear.kicad_symdir` | `AMS1117-3.3` and its parent `AP1117-15` | copied from `PCBLibraryTests/Fixtures` |
| `RF_Module.kicad_symdir` | `ESP32-S3-WROOM-1` | copied from `PCBLibraryTests/Fixtures` |
| `power.kicad_symdir` | `GND` | copied from `PCBLibraryTests/Fixtures` |
| `power.kicad_symdir` | `+3V3` | symbol library master, downloaded 2026-10-30 |
| `Switch.kicad_symdir` | `SW_Push` | symbol library master, downloaded 2026-10-30 |
| `Connector_Generic.kicad_symdir` | `Conn_01x04` | symbol library master, downloaded 2026-10-30 |
| `Transistor_Array.kicad_symdir` | `ULN2003A` and its parent `ULN2003` | KiCad 10.0.8 symbol library |

The files copied from `PCBLibraryTests/Fixtures` were downloaded from master on
2026-10-29.
