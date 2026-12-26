# Move your Dune server to NextGen in DST

**DST 17.0.0 and later**

Use this guide if you already run a self-hosted world in **DST Windows** or **DST Docker** and want to move it to NextGen. The move restores your world database into a new NextGen VM and keeps your original Battlegroup ID. If you want a blank world, choose **Create a new world** during NextGen setup.

**Plan for downtime. Keep the old server and your backup. Run only one copy of the battlegroup at a time.**

## 1. Get ready before taking the old server offline

- Open **DST 17.0.0 or later** on Windows. Open **Setup Wizard → Set up NextGen**. If the app opens to your existing dashboard, you can also go to **Settings → Server backend**, select **NextGen**, and open the setup controls there.
- Choose **This PC** or **Another Hyper-V host on your LAN**. The computer that will run the VM needs Hyper-V, **40 GiB of available RAM** to start it, and an eligible fixed drive with **128 GiB free** for the new VM. Allow room for your database backup as well. For a separate Hyper-V host, have its address and administrator credentials ready. It needs PowerShell Remoting, an external Hyper-V switch with DHCP, and internet access for the guest to reach Ubuntu and Steam. For a separate host, select **Test host connection and find VM** before taking the old server offline. If DST shows **Prepare Windows** on this PC, finish that step and restart Windows if prompted. Use a host where NextGen can create a new VM. If DST finds a VM already named **DST-NextGen**, setup takes you to the existing connection instead of replacing that VM.
- Find your **original Battlegroup ID**, **original Funcom self-hosting token**, and **hosting slot number**. The Battlegroup ID is the full identifier beginning with `sh-`, including the letters at the end. It is different from the server name players see. If the backup filename includes the full ID, you can copy it from there. On DST Windows, if you have a matching backup settings file, open it in Notepad and look for `name` under `metadata` at the top. For the slot number, see the FAQ below. Keep the token private.
- Save a record of your current server settings and network setup. Note your server name and region, Official Settings and custom INI values, public or LAN access, router forwarding, and any backup or restart schedules you want to recreate.

## 2. Make and download the final backup

1. Ask everyone to return from **Deep Desert** and sign out. The move requires every character to be offline in the backup. Returning from Deep Desert first protects carried items when restoring.
2. On the **old server**, go to **Server Settings**, select **Stop Battlegroup** and wait until the battlegroup is stopped. Keep the Windows VM running, or in Docker keep the stack and database available, so you can still take and download the backup.
3. In the old server’s **Database** page, select **Take Backup**. Wait for it to finish. In the backup list, use the download arrow marked **Download to your PC** on the backup you just made. Save the database archive on a local drive of the Windows PC running DST Setup. **Choose world backup** accepts a `.backup` or `.dump` database archive. If you also saved a settings bundle, keep that ZIP separately.
4. Keep the old battlegroup stopped from this point. Avoid any scheduled startup or restart that could bring it back online during the move.

## 3. Move the world in DST Setup

1. On the NextGen setup screen, select **Move an existing world** under **World setup**.
2. If DST asks you to choose a **Hyper-V network switch**, select the one you prepared for this VM. For public hosting, choose an **external switch** connected to your router so the VM gets its own address on your LAN. Then select **Choose world backup** and pick the database archive you just downloaded.
3. Enter the **Original Battlegroup ID**, **Original Funcom hosting slot**, **Server name**, and **Region**. Enter the **Funcom self-hosting token for the original world**. Use the original world’s slot and token together.
4. Confirm that the old battlegroup is still stopped. Check **The original battlegroup is shut down**, then select **Move world to NextGen**.
5. Leave DST open while it creates the VM, downloads the game server, restores the backup, and pairs the new VM. The status shows which step is running. Downloading and importing the game files can take a while. If setup reports an error, read the message before using **Retry world move**. When setup finishes, DST selects the restored NextGen world and leaves its battlegroup stopped.

## 4. Review settings, start, and test

1. On the restored world, review **Server Settings → Official Settings** and reapply any custom settings you want before the first start. Recheck schedules and other host-side settings.
2. Go to **Settings → Server backend → Player access**. Choose **Private (local network)** or **Public (internet)**. For public access, review the VM’s detected public IPv4 address and save it. Reserve the NextGen VM’s LAN address on your router, then forward **TCP 31982** and the **UDP map ports shown by DST** to that VM. If your rules still point at the old server, update them to point at NextGen.
3. On **NextGen**, go to **Server Settings** and select **Start Battlegroup**. Wait for the maps you need to show ready. Join with an existing character. Check their inventory and progression, visit a base, and confirm that travel works. For a public server, have someone outside your home network join as well.
4. Once those checks pass, let players know the server is back. Keep the old server and the final backup available until you’re satisfied with the move.

## FAQ

### What advantage does NextGen have over Kubernetes?

**NextGen can run more maps with the same amount of RAM.** Say your VM has 40 GB of RAM and you’re running Overmap, Hagga Basin and Deep Desert. Why might Polar Sink refuse to start when the VM still shows free memory?

**On Kubernetes**, the scheduler counts the full amount of RAM each map’s pod requests, even when the map is using less. Those three requests can leave too little room for Polar Sink. The unused RAM still shows up as free in the VM, but Kubernetes has already counted it toward the other maps.

**On NextGen**, open **DD Atlas → Lifecycle**, enable **Share available guest RAM between maps** and select **Save memory policy**. NextGen checks available RAM against a smaller startup estimate. That can let Polar Sink start alongside the other three maps on the same 40 GB VM. Each map keeps its own memory limit.

**What did we see on our live NextGen server?** During development, we had 11 game servers running and ready, including Polar Sink and five Testing Stations. With one player online, **30.9 GiB of 62.4 GiB was still available**. Several maps had just started. These screenshots show the headroom at that moment. Measuring the difference would require the same workload on Kubernetes.

![All 11 game servers running and ready, with one player in Hagga Basin](img/nextgen-game-servers.png)

![Map memory showing 30.9 GiB available out of 62.4 GiB of guest RAM and a 2.0 GiB startup reserve](img/nextgen-map-memory.png)

Leave room for busy periods. If several maps need more memory at once, the VM can still run out of RAM.

**Which maps should I keep running?** Use **Keep Warm** for maps your group visits often. Leave less popular supported maps on demand to save RAM until someone visits. The first player may wait while the map starts.

**If your Kubernetes server runs well, there’s no need to switch.** Both options support local and LAN Hyper-V hosts. NextGen is worth considering if you want to balance memory use against travel times. Switching alone doesn’t guarantee lower CPU usage or better game performance.

### What moves with my world?

The move restores the gameplay database and reuses the original Battlegroup ID. The database contains your saved characters, progression, items, bases, structures, blueprints, and vehicles as of the backup. The wizard validates the archive and checks that the restore preserves character identities and record counts for bases, building pieces, vehicles, and inventory items. Check important characters and possessions in game before reopening to everyone.

### What do I need to set up again?

The move takes a **database archive**. Keep a separate copy of INI settings and host configuration. Review Official Settings, public or LAN access, router rules, schedules, portal accounts and permissions, and optional services such as Live Maps. Set up Live Maps on the new NextGen host if you want to use them.

### Where do I find the Funcom hosting slot number?

Use the number for the token that runs the old world. DST checks this against the token’s `TokenIndex`. If you have the token but don’t know the number, open **Windows PowerShell** on your own PC and paste the block below. Paste the original token when prompted. The prompt hides it and the command displays only the slot number. This runs locally and requires no administrator access.

```powershell
& {
    $token = Read-Host 'Paste the original Funcom hosting token' -AsSecureString
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($token)
    try {
        $parts = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer).Trim().Split('.')
        if ($parts.Count -ne 3) { throw 'Copy the full Funcom self-hosting token and try again.' }
        $payload = $parts[1].Replace('-', '+').Replace('_', '/')
        $payload = $payload.PadRight($payload.Length + ((4 - ($payload.Length % 4)) % 4), '=')
        $claims = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json
        if ([string]$claims.TokenIndex -notmatch '^[0-9]{1,5}$') { throw 'No valid hosting slot was found in this token.' }
        "Original Funcom hosting slot: $($claims.TokenIndex)"
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
        $token.Dispose()
    }
}
```

If you’re unsure which token or Battlegroup ID belongs to the old world, pause before moving it. Share the error text with support and keep your token and backup private.

### Setup rejected my backup or token. What should I check?

- **Backup type** — use the downloaded database archive (`.backup` or `.dump`). If you have a backup bundle ZIP, use the database archive inside it.
- **Players still online** — check that everyone signed out before the export. If you need a new export, keep NextGen stopped while preparing it on the source.
- **Token or slot mismatch** — copy the full original Battlegroup ID and use the token and hosting slot from the same world.
- **Disk space or incompatible map partitions** — read the setup error before retrying. Keep the original server and backup intact. If setup reports that the VM already contains a restored world from a different backup, use a fresh NextGen VM for the replacement backup.

### Can I go back to the old server?

Yes, while the original installation and data are still available. **Stop NextGen first.** If you changed public port forwarding, point it back to the old server. To manage the old DST Windows server from the same app, go to **Settings → Server backend** and select **Kubernetes**. For DST Docker, open the original Docker portal. Start the original battlegroup and test a login. Gameplay saved on NextGen after the move stays on NextGen. Players resume from the save still on the old server.

### The server is showing Ready. Why can’t someone join from outside my network?

On the NextGen host, go to **Settings → Server backend → Player access** and select **Run check** under **Connection check (P34 / can’t join)**. Check the saved public address and make sure your router forwards the displayed game ports to the **new VM**. Test again from outside your network.
