# AfterShock for iOS

A native iOS FidoNet point mailer and message reader with built-in **Binkp (`binkd`) polling**, **FTS-0001 / FSC-0039 Type 2+ packet & ZIP ARCmail bundle processing**, a **local FidoNet Address Book**, and full **English** and **Dutch (Nederlands)** localization.

## Features

- **Binkp (`binkd`) Polling**: Connects to your boss/uplink node over TCP (default port `24554`), supports **CRAM-MD5** and plain-text authentication, uploads outbound `.pkt` packets (`M_FILE` / `M_GOT` / `M_GET` / `M_SKIP`), and downloads inbound packets and mail bundles.
- **Scheduled Auto-Polling**: Automatically polls your boss node at configurable daily times (e.g., `08:00, 20:00` or custom times via a native time picker), using foreground timers while active and iOS `BGAppRefreshTask` in the background.
- **FidoNet Packet & Bundle Processing**: Parses and creates Type 2+ `.pkt` files, extracts PKZIP ARCmail bundles (`.mo0`–`.su9`, `.zip`), supports `CP437`, `CP866` (with Russian `Н` → `H` option), `CP850`, `CP1251`, `LATIN-1`, `KOI8-R`, and `UTF-8`, and deduplicates messages via `MSGID`.
- **Read & Write FidoNet Messages**: Browse `NETMAIL` and Echomail areas, read messages with quote highlighting, previous/next navigation, and toggleable kludges, and compose/reply to Netmail or Echomail messages packed straight into your outbound spool.
- **Local FidoNet Address Book**: Manage FidoNet nodes and points locally, save senders directly from messages, and pick any node or point straight from the message editor.
- **In-App Configuration**: Configure your FidoNet node/point number, boss node number, host, port, session & packet passwords, CRAM-MD5, auto-toss, scheduled poll times, timeout, origin, tearline, codepage, templates, font size, and retention limits directly in the **Settings** tab (synchronized with iOS Settings).
- **Full Dutch Translation**: Complete Dutch (`nl`) localization across all app screens, alerts, and `Settings.bundle`.

## Install via BariStore (or AltStore / SideStore)

Add this source URL in **BariStore → Options → Sources → Add Source**:

```
https://raw.githubusercontent.com/ruditimmermans/aftershock-ios/master/apps.json
```

Then select **AfterShock** to install and receive future updates directly inside BariStore.
