# Install IPSurf for Mac

[Русский](INSTALL.ru.md)

IPSurf for Mac requires macOS 15 or later on Apple silicon and uses your own server. If another person already runs IPSurf on
their server, ask for a device access key. You can also install the server part on your own VPS from the app.

## Download and verify

1. Open [GitHub Releases](https://github.com/viktorvich/ipsurf-mac/releases). Read the release notes for the system requirements,
   package hash and included codecs.
2. Download the signed `.pkg` from **Assets** if there is one. GitHub's automatic source archives are for
   [building with Xcode](../README.md#build-from-source).
3. In Terminal, from the download directory, run the commands below. Replace the filename if you downloaded a different
   version. Compare the SHA-256 with the release notes. The second command should report `accepted` and
   `source=Notarized Developer ID`. If either check fails, get a fresh copy from the release before installing.

```sh
shasum -a 256 ipsurf-mac-0.2.13.pkg
spctl --assess --verbose=2 --type install ipsurf-mac-0.2.13.pkg
```

## First launch

1. Open the package and finish the installer. Open **IPSurf for Mac** from **Applications**.
2. In **System Settings → General → Login Items & Extensions → Network Extensions**, turn on the IPSurf filter when
   macOS asks. Enter an administrator password if prompted. When macOS asks whether IPSurf can filter network content,
   choose **Allow**. The browser stays closed until it can verify its filter.
3. Choose **Access key** and paste the key or open its QR image. To use your own VPS, choose **Install on my server**,
   enter the SSH address and login, and compare the SSH host key fingerprint with your provider's console before accepting
   it. Keep your access key private. [Server requirements](../README.md#your-server)
4. The toolbar turns green when the exit is verified. **Server → Leak Test** shows the observed IP and checks the clock,
   WebRTC and location. The [measurements](LEAKS.md) describe what the test covers.

## Update or recover

- Quit IPSurf and install the new signed package over the old one. Your profiles, sign-ins, history and tabs stay.
  The network filter is replaced only if its version changed.
- If another VPN or firewall has a macOS content filter, macOS may interrupt its open TCP connections during a filter change.
  IPSurf asks first when it detects this case. Choose **Later** if you need to keep those connections open.
- While the browser shows **Checking…** or **No network**, wait for the verified route. Use **Server → Check the Route Again**
  and **Server → Connection Log…** for details. If the exit address changed unexpectedly, compare it with your server before
  accepting it.
- If a provider changes the public address outside your server, the app detects a different address at its next successful
  verification. Use a server with a stable public address for allowlists. [Routing limits](../README.md#security-model)

## Remove

Use **IPSurf for Mac → Remove the Network Filter…** before moving the app to the Trash. To clear its local data, remove
`~/Library/Application Support/IPSurf for Mac` and the **IPSurf for Mac servers** and **IPSurf for Mac Safe Storage**
items in Keychain Access. These steps remove saved profiles and site data. To remove IPSurf from your VPS, run
`sudo ip-browser-manage uninstall` on that server.
