# LaptopCheck

Complete hardware check for Windows laptops, in one PowerShell command. Made for checking a second-hand or new laptop before you trust it: every component gets a test, a result and a health percentage.

![LaptopCheck running in Windows PowerShell](images/demo.gif)

*Sample run. Values differ on every laptop.*

## Run it

Right-click the Start button, choose **Terminal (Admin)** or **Windows PowerShell (Admin)**, and paste:

```powershell
irm https://raw.githubusercontent.com/CDAVIO/LaptopCheck/main/LaptopCheck.ps1 | iex
```

Nothing is installed. The standard check takes about five minutes and asks a few questions along the way (did you hear the sound, did the screen look right).

For the extended check, which adds a 10 minute processor test, more memory passes and a read scan of the whole drive:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/CDAVIO/LaptopCheck/main/LaptopCheck.ps1))) -Full
```

To run a downloaded copy:

```powershell
powershell -ExecutionPolicy Bypass -File .\LaptopCheck.ps1
```

## What it checks

| # | Test | What happens |
|---|------|--------------|
| 1 | Model | Manufacturer, model, machine type, serial number, BIOS version, Windows install date. |
| 2 | Windows license | Edition, activation state, license type (OEM, Retail, Volume KMS or MAK), permanent or expiring, genuine validation, the key stored in the firmware by the manufacturer. Shows the product key, copies it to the clipboard and saves it to a file on the Desktop. |
| 3 | Battery | Design capacity, full charge capacity, **health %** and **charge cycles**. |
| 4 | Processor | Full-load stress test on every thread with result verification, speed and temperature under load, hardware errors recorded by Windows. |
| 5 | Memory | Installed modules and slots, then a write and verify test of the free memory with six patterns. |
| 6 | Storage | Every SSD and HDD: health %, wear, power-on hours, power cycles, temperature, SMART failure prediction, reallocated and unreadable sectors. Then a write, read and verify test with speed. `-Full` adds a read scan of the whole surface. |
| 7 | Graphics | Adapters, drivers, video memory, driver crashes recorded by Windows, and a full-screen 3D render test with frame rate and GPU load. |
| 8 | Display | Panel model, size, resolution, then full-screen colors to look for dead pixels, lines and uneven backlight. |
| 9 | Audio | Sound card and driver, a left / right / sweep speaker test, and a microphone recording test. |
| 10 | Camera | Camera and driver, then the live image in the Windows Camera app. |
| 11 | Wi-Fi and Bluetooth | Adapters and drivers, connection speed and signal, visible networks, internet access. |
| 12 | USB ports | Controllers, faulty devices, and a live port test: plug a device into each port and watch it get detected. |
| 13 | System | Every device with a problem in Device Manager, keyboard and touchpad, BIOS password (Lenovo), company domain or device management lock, blue screens and unexpected shutdowns. |

Every line ends in one of these:

```
[  OK  ]   passed
[ WARN ]   works, but something needs attention
[ERROR ]   failed or defective
[ SKIP ]   could not be tested
```

Every test ends with `Result: COMPLETED`, `WARNING`, `ERROR` or `SKIPPED`, and the summary lists all of them with the overall health, the charge cycles and a usage level (like new, lightly used, used, heavily used).

## Report

The full report is saved as a text file on the Desktop: `LaptopCheck-<model>-<date>.txt`. The product key is masked in the report, so the report is safe to send to a seller or a buyer.

The product key itself is saved separately as `LaptopCheck-WindowsKey.txt` on the Desktop. Keep that file private.

## Options

| Option | Effect |
|--------|--------|
| `-Full` | Extended check with the drive surface scan. |
| `-Unattended` | No questions. Tests that need a person are reported as SKIPPED. |
| `-SkipDisplay` | Skip the full-screen display test. |
| `-HideKey` | Do not show, copy or save the Windows product key. |
| `-NoReport` | Do not save the report or the key file. |
| `-ReportPath <file>` | Save the report to this file. |
| `-CpuSeconds <n>` | Length of the processor stress test. |
| `-ScanMinutes <n>` | Time limit per drive for the surface scan. |
| `-PassThru` | Return the result as an object, for scripts. |

## How health is calculated

- **Battery**: full charge capacity divided by design capacity. 80 % or more is good, below 50 % means replace.
- **Storage**: 100 minus the wear reported by the drive, reduced for reallocated, unstable or unreadable sectors. A drive that predicts its own failure, corrupts data or has unreadable blocks scores 0.
- **Other tests**: 100, minus 10 for every warning and 40 for every error. The same deduction is the upper limit for the battery and storage scores.
- **Overall health**: the average of the tests that produced a score. If any test ends in ERROR, the verdict is `PROBLEMS FOUND` regardless of the percentage.

## About the license check

`ORIGINAL` means Windows is activated with an OEM or retail license and passes its own genuine validation. A Volume (KMS or MAK) activation is reported as `NOT A PERSONAL LICENSE`: that is how company computers and unauthorised activators work, and a private second-hand laptop should not have it.

On a laptop with a digital license, the installed key is a generic key shared by every computer of that edition. The script says so when it sees one. The firmware (OEM) key is the unique key of the laptop.

## Limits

- Run it as Administrator. Without it, drive wear, SMART data, temperature and the surface scan are not available.
- The memory test covers the memory that is free while Windows runs. To test every byte, run `mdsched.exe` and restart.
- The render test runs on the graphics adapter that drives the screen. On laptops with two adapters, the second one is checked through its driver state.
- Some batteries do not report a cycle count, and some drives behind RAID controllers do not report SMART data. The script says so instead of guessing.
- Software cannot test the keyboard key by key, the hinges, the charger or the case. The summary lists what to check by hand.

## Requirements

Windows 10 or Windows 11, with Windows PowerShell 5.1 (built in) or PowerShell 7.

## Privacy

Everything runs on the laptop. The only network access is one connection to the Microsoft connectivity test server, to tell whether the internet works. Nothing is uploaded.

## License

MIT. Copyright © 2026 CDAV.IO
