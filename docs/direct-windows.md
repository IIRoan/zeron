# Zeron 2.0 for Windows on a local network

Extract the entire portable ZIP and open **Zeron.exe**. The Linux engine
owns the projects, chats, files, agents and terminals. The Windows viewer
includes the fork's workbench and keeps its display preferences locally.
It loads the layout packaged alongside the executable. It never registers
Windows plugin paths with Linux. Server plugins such as PR Review and
project administration are outside the desktop gateway's API.

## Pairing

1. On the same LAN as the Linux computer, open the Windows app.
2. On the Linux computer, run `zeron-zgx-pair` and paste the key into the Windows app
   within ten minutes. Pair only an account you trust with your Linux shell.
3. On subsequent launches the app uses the pairing saved for that Windows
   account with DPAPI. If Linux rejects it, select **Pair again** and enter
   a new one-time key. Temporary network outages reconnect automatically.
   To replace a working pairing, quit the app and run `Zeron.exe --pair`.

The Linux shortcut invokes the separate desktop gateway from commit
`713462998`. To list and revoke desktop devices use that gateway.

```sh
~/.local/libexec/zeron-desktop-gateway --desktop devices
~/.local/libexec/zeron-desktop-gateway --desktop revoke DEVICE_ID
```

## Building

Use an engine in local-only mode and the desktop gateway from the previous
Windows client branch. It listens on loopback. The LAN proxy terminates
TLS for that gateway and accepts connections only from its private subnet.
Keep the server and CA private keys on Linux. Check the actual interface
address, the proxy's bind address and the certificate's subject alternative
names together. A change to the pinned address or CA requires a new build
and a fresh pairing.

The fork's Cargo patch uses a local ZGX Git URL. Export the locked sources
on Linux, where that repository is available. The exporter checks the
fork's ancestry and uses Cargo's source replacement for the Windows guest.
It takes only the public CA certificate. It never packages a pairing.

```sh
python3 scripts/export-direct-windows.py --address "$LAN_IP:27816" \
  --ca ~/.config/zeron-remote/lan/ca.pem --output /var/tmp/zeron-inputs.tgz
```

Extract that archive to a short path on Windows with Rust for MSVC,
Visual Studio C++ Build Tools, CMake and the Windows SDK installed.
Run `build.cmd` there. Copy the resulting
`apps/zgx/target/release/zeron-zgx.exe` and the x64 MSVC redistributable
CRT folder (Visual Studio Build Tools, under VC/Redist/MSVC) back to Linux.
From the same source checkout, package it with the interface, workbench,
license notices and first-run instructions.

```sh
python3 scripts/package-direct-windows.py --exe /var/tmp/zeron-zgx.exe \
  --version 0.3.39-2.0 --crt /var/tmp/Microsoft.VC143.CRT \
  --output Zeron-2.0-Windows-x64.zip
```

Check the output on Windows by extracting it to a new directory, pairing
with a disposable desktop profile, opening a chat and relaunching the app.
Revoke the test pairing afterwards. Distribute only the portable ZIP.
