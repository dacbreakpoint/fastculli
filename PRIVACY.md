# Privacy Policy — FastCulli

*Last updated: November 2026*

FastCulli is built to respect your photo library and your privacy by design.

## Summary

- **No accounts, no cloud backend, no tracking.** FastCulli does not collect, sell, or share any personal data.
- **No analytics or third-party SDKs.** The app includes zero advertising, analytics, telemetry, or third-party tracking SDKs.
- **Apple Photos stays on your device.** When you use Local mode, FastCulli reads thumbnails/previews directly from Apple Photos on your iPhone or iPad, and applies your favourite or deletion decisions locally through Apple's PhotoKit APIs. Your local photos are never uploaded by FastCulli.
- **Optional Immich server connection.** If you choose to connect your own self-hosted Immich server, FastCulli communicates **only** with the server URL you enter, using the API key you provide (stored locally in your device's Keychain). FastCulli downloads medium-resolution previews to your device for offline culling and sends back only favourite (`isFavorite`) updates.

## Data Stored on Your Device

FastCulli stores the following data locally inside its app sandbox on your iPhone/iPad:
- A local SQLite database of culling progress, review marks, pending verdicts, and cached metadata.
- Optional downloaded Immich preview images (which you can remove at any time from the app).
- Your app preferences (e.g., culling layout, Wi-Fi-only preference).
- Your optional Immich API key in the iOS Keychain.

Deleting the app from your device removes all local FastCulli data.

## Permissions Used

- **Photo Library Access:** Used only to display your Apple Photos for culling, save your hearts (favourites), move reviewed items to Recently Deleted upon your explicit confirmation, and optionally sync Immich hearts to matching photos in Apple Photos.
- **Local Network (Optional):** Used only if you connect FastCulli to an Immich server hosted on your home LAN or private VPN/Tailscale network.

## Contact

Questions about privacy? Reach out via [dacbreakpoint.com](https://www.dacbreakpoint.com) or open an issue on [github.com/dacbreakpoint/fastculli](https://github.com/dacbreakpoint/fastculli).
