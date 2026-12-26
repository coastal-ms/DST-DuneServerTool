# DST · Dune Server Tool

**Host Dune: Awakening on Windows with NextGen or Kubernetes, or manage your local Solo save.**

By **Coastal** · Discord **@allcoast**

[![Latest release](https://img.shields.io/github/v/release/coastal-ms/DST-DuneServerTool?sort=semver)](https://github.com/coastal-ms/DST-DuneServerTool/releases/latest) [![Lint PowerShell](https://github.com/coastal-ms/DST-DuneServerTool/actions/workflows/lint.yml/badge.svg)](https://github.com/coastal-ms/DST-DuneServerTool/actions/workflows/lint.yml) [![License: Apache 2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

### [Download DST](https://github.com/coastal-ms/DST-DuneServerTool/releases/latest/download/DuneServerSetup.exe) · [Install guide](https://duneservertool.com/install) · [Join Discord](https://discord.gg/tj2x7cywSC)

[Features](#what-you-can-do) · [Screenshots](#take-a-look) · [Remote access](#remote-access-and-player-portal) · [Live Maps](#live-maps) · [Help](#help-and-updates) · [Build from source](#build-from-source)

---

## Get started

1. Download and run **DuneServerSetup.exe** from the [latest release](https://github.com/coastal-ms/DST-DuneServerTool/releases/latest).
2. Choose **Solo only** or **Self-Hosted + Solo** during installation.
3. Launch **Dune Server** from the Start Menu and connect your save or set up your server.

| Choose | What you need |
| --- | --- |
| **Solo only** | A supported local Retail Solo save. No VM or server setup required. |
| **Self-Hosted + Solo · NextGen** | Funcom self-hosting credentials and a supported Hyper-V host on this PC or your LAN. Use the setup wizard to create or move a world. |
| **Self-Hosted + Solo · Kubernetes** | A supported Hyper-V host on this PC or your LAN. Use the Setup Wizard to deploy a new Funcom Kubernetes VM or connect to an existing one. |

To deploy a new Kubernetes VM, open the **Setup Wizard** and choose the option for your host.

- **On this PC:** Choose **No — set one up for me**, then select **Run initial-setup** at the install step. DST launches Funcom’s installer to import and start the VM.
- **On another Hyper-V host:** Choose **Hyper-V over LAN**, then select **Install VM on host** at the install step. DST transfers the Funcom Self-Hosted Server image from this PC and imports and starts the VM on the remote host.

NextGen has been a stable hosting option since DST 17.0.0. You can keep using your Kubernetes server or follow the [migration guide](docs/nextgen-migration.md) to move your world to NextGen with its original Battlegroup ID. Both server backends include the same Solo tools.

[DST Docker](https://github.com/coastal-ms/DST-Docker) has its own installer for Linux and WSL.

**Windows requirements** include Windows 10 or 11, PowerShell 7, Microsoft Edge WebView2 Runtime and the x64 .NET 10 Desktop Runtime for builds that request it. See the [install guide](https://duneservertool.com/install).

### Dotnet runtime

If DST Setup asks for the **.NET 10 Desktop Runtime (Windows x64)**, allow the Microsoft download. Setup skips it when a compatible version is installed. Browser-only clients do not need this runtime.

If the download fails, [download the x64 Desktop Runtime directly from Microsoft](https://aka.ms/dotnet/10.0/windowsdesktop-runtime-win-x64.exe) or choose **.NET Desktop Runtime → Windows → x64** on [Microsoft’s .NET 10 page](https://dotnet.microsoft.com/en-us/download/dotnet/10.0). Choose the latest stable 10.0 patch, at least 10.0.10. You can download it on another PC and copy it to the DST host.

Run the Microsoft installer on the DST host, restart if prompted, then retry DST Setup. If the check still fails, run `dotnet --list-runtimes` in PowerShell and share the Microsoft.WindowsDesktop.App and Microsoft.NETCore.App version lines with support. See the [Discord FAQ](https://discord.com/channels/1517599283757453333/1585919561272795268) for troubleshooting.


## What you can do

| Area | Tools |
| --- | --- |
| **Server operations** | Monitor the VM, battlegroup, maps and player counts. Check for Funcom updates and apply them from **Server updates**. |
| **NextGen memory and maps** | See available guest RAM and map usage, set per-map limits, and use **Keep Warm** for busy maps. Other supported maps start when players travel to them. |
| **Players and inventory** | Find players, manage progression, inspect inventory and storage, adjust currencies, grant items and appearances, and repair equipment. |
| **World and economy** | Manage bases, vehicles, blueprints, Landsraad and the Exchange. Run the Market Bot with formula or market-follow pricing. |
| **Configuration** | Edit server and local-client settings with typed controls, backups and visible action requirements. |
| **Backups and data** | Create and restore backups, set schedules, import data, run SQL and use migration tools. |
| **Maps** | View live observations and recorded storm trails, or browse the static Deep Desert reference atlas. |
| **Solo saves** | Manage settings, backups, items, vehicle kits, cosmetics, currencies, augments, skills and Journey progression. |

Browse the [website and feature tour](https://duneservertool.com/) for more.

## NextGen map hosting on Hyper-V

[What advantage does NextGen have over Kubernetes?](docs/nextgen-migration.md#what-advantage-does-nextgen-have-over-kubernetes)

NextGen runs the Dune: Awakening game server in an Ubuntu VM on Hyper-V. Open **DD Atlas → Lifecycle** to see available guest RAM, startup reserve and memory use by map. Enable **Share available guest RAM between maps** to let more maps start while keeping individual RAM limits. Use **Keep Warm** for frequently visited maps and let supported optional maps start when players travel to them.

| | NextGen | Kubernetes |
| --- | --- | --- |
| **Server environment** | Ubuntu VM managed through DST on a local or LAN Hyper-V host | Funcom Kubernetes VM on a local or LAN Hyper-V host |
| **Map controls in DST** | Guest and per-map memory readings, per-map limits, Keep Warm and on-demand startup for supported maps | Battlegroup and map status for the Kubernetes server |
| **Existing world** | Move it with its original Battlegroup ID using the setup wizard | Continue managing it on Kubernetes |

Creating a NextGen VM requires 40 GiB of available RAM and 128 GiB of free disk space on the Hyper-V host. Guest memory use varies with the world, active maps and player activity. See the [DST 17 map memory walkthrough](https://duneservertool.com/features/#map-memory) and the [migration guide](docs/nextgen-migration.md).

In a DST 17.0.0 server snapshot, **11 maps were Ready at once** with one player online and guest RAM sharing enabled. The six named maps were Overmap, Hagga Basin, Deep Desert, Polar Sink, Arrakeen and Harko Village. Five Testing Stations were also Ready.

## Take a look

Follow the [DST 17 walkthrough](https://duneservertool.com/features) from setup through a running server, map controls, and updates. The screenshots use fictional server, player, and save data, the built-in static map atlas, and redacted captures of Command Deck and Live Maps.

<details open>
<summary><strong>Choose how to host</strong></summary>

![DST 17 Setup Wizard with the available install paths, including Set up NextGen](docs/img/setup-choices.png)

Create a new NextGen or Kubernetes server on this PC or a LAN Hyper-V host, move an existing world to NextGen and keep its Battlegroup ID, or connect to an existing server.
</details>

<details>
<summary><strong>Check the running battlegroup</strong></summary>

![DST 17 Server Overview with Arrakeen, Deep Desert, Hagga Basin, and Overmap ready in the demo](docs/img/server-health.png)

Check map readiness, player counts, and the database, gateway, and Director.
</details>

<details>
<summary><strong>Explore Command Deck</strong></summary>

![DST 17 Command Deck showing the Arrakis globe, four ready maps, and the shortcut dock](docs/img/command-deck.png)

Choose **Try Command Deck** to open the optional World view. The globe shows reported map status, and the dock opens tools such as DD Atlas, Players, and Database.
</details>

<details>
<summary><strong>Set map memory and startup behavior</strong></summary>

![DST 17 demo showing Hagga Basin using 8.4 GiB of its 16 GiB limit](docs/img/map-memory.png)

With the same four maps from Server Overview running and ready in the demo, the VM has 23.5 GiB of its 48 GiB available. Hagga Basin uses 8.4 GiB of its 16 GiB limit.

Choose which maps stay warm, which start on demand, and whether warm maps start in sequence. Saved memory limits apply at the next map startup.
</details>

<details>
<summary><strong>Explore the DD Atlas and Live Maps</strong></summary>

![DD Atlas showing the full Deep Desert seed layout, the point-of-interest legend, and the Live state tab](docs/img/dd-seed-maps.png)

Switch between the twelve Coriolis layouts and filter points of interest in the DD Atlas.

![Live state showing the full Deep Desert terrain, worm markers, a spice field, and the layers panel](docs/img/live-maps.png)

Open **Live state** to see server observations after [setting up Live Maps](#live-maps). Both Live Maps screenshots show live observations with server identifiers masked.

![Live state showing the full Hagga Basin map with live vehicle, base, and resource observations](docs/img/live-maps-hagga.png)
</details>

<details>
<summary><strong>Manage players</strong></summary>

![DST 17 Player Administration with Spice Melange selected in Give & repair for a fictional character](docs/img/gameplay-admin.png)

In **Gameplay Admin → Players**, choose a character to review inventory and progression, give items and appearances, or repair equipment. The screenshot uses a fictional character and the shipped v17 item catalog.
</details>

<details>
<summary><strong>Follow a Funcom update</strong></summary>

![DST 17 Server updates showing a sample completed update with backup, migration, and restart stages](docs/img/server-updates.png)

Check for a new build and follow the update progress from the same page. **Update with Tank support** retains enabled Regis Tank support on compatible builds.
</details>

<details>
<summary><strong>Manage a local Solo save</strong></summary>

![DST 17 Solo character progression controls with a fictional save](docs/img/solo-progression.png)

Manage a supported Retail Solo save with validation, retained backups, and character and inventory tools.
</details>

## Remote access and Player Portal

The Browser Portal works on phones, tablets and PCs through **Tailscale Funnel**, using host-created accounts. Native mobile apps and legacy Cloudflare remote tunnels are retired.

Hosts can create a **Player** account and link it to a game character. Player-only logins open a focused portal for that character, with maps and permitted character tools. They cannot manage other characters or run server commands. Changing an account's role or character link signs out its existing sessions.

Local setup, credentials, SSH, PowerShell and other host-only controls remain on the DST computer. Account roles determine the tools available remotely.

## Live Maps

**Existing Live Map users must switch to the VM-hosted process introduced in v16.6.0.**

The server owner opens **Settings → VM-hosted Live Map → Set up VM-hosted map** in the local DST interface. DST installs the helper automatically inside the existing VM. Remote players continue using their DST portal login; they do not install a separate helper.

Administrators open **DD Atlas → Live state**. Player-only users open **Map → Live map**. Each portal account saves its own layer selections, and collection combines requests from active viewers.

Read the [pinned Live Map FAQ](https://discord.com/channels/1517599283757453333/1563797818626547725) for migration steps, resource guidance and common questions.

## Backups and action requirements

- Database and save changes use scoped writes, backups, verification and recovery paths.
- Solo save changes require Dune to be closed. DST retains the current save and rolls back if verification fails.
- Character tools show when the player must be offline. Storage changes can require a battlegroup or map restart; follow the displayed editing requirement.
- Destructive actions require confirmation. Experimental controls are identified separately.
- The local portal uses a per-launch token. Secrets are excluded from diagnostics and repository files.

## Help and updates

| Looking for | Go to |
| --- | --- |
| Setup and installation | [Install guide](https://duneservertool.com/install) |
| Questions and community help | [DST Discord](https://discord.gg/tj2x7cywSC) |
| Bug reports | [Open an issue](https://github.com/coastal-ms/DST-DuneServerTool/issues/new/choose) |
| Stable and test downloads | [GitHub Releases](https://github.com/coastal-ms/DST-DuneServerTool/releases) |
| Active test guidance | [Testing page](https://duneservertool.com/testing) |
| Release history | [Changelog](CHANGELOG.md) |

For a bug report, use **Help → Create Diagnostics Package** and attach the generated ZIP. Keep passwords and raw credentials out of public posts.

<details>
<summary><strong>Default installation and data paths</strong></summary>

| Purpose | Path |
| --- | --- |
| Installed app | `C:\Program Files\Dune Server\` |
| Config and state | `%APPDATA%\DuneServer\` |
| Runtime logs and URL | `%LOCALAPPDATA%\DuneServer\` |
| Default VM key | `%LOCALAPPDATA%\DuneAwakeningServer\sshKey` |

</details>

## Build from source

<details>
<summary><strong>Build requirements and commands</strong></summary>

Requires PowerShell 7, Node.js, .NET SDK and Inno Setup 6.

```powershell
pwsh app/installer/Build-Installer.ps1
```

Installer output: `app/installer/output/DuneServerSetup.exe`.

To build and check the WebUI:

```powershell
cd webui
npm ci
npm run build
npm test
```

Read the [contribution guidelines](CONTRIBUTING.md) to get involved.

</details>

## License

[Apache License 2.0](LICENSE). Redistributions must preserve [NOTICE](NOTICE) and credit Coastal as the original author.
