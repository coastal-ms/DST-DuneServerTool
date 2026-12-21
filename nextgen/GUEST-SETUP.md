# Prepare a NextGen guest

For a fresh VM on another Hyper-V server, choose **Another Hyper-V host on your LAN** in DST Setup. Enter the server address and administrator credential. DST downloads its verified Ubuntu image from Canonical during setup, selects the largest eligible fixed drive, and uses the server's external switch. If the server has several external switches, choose the one that reaches your router. Provide the Funcom self-hosting token for this new world when prompted. DST boots and pairs the guest from Windows. The server needs working PowerShell Remoting, DHCP on the external switch, and outbound access from the guest to Ubuntu and Steam.

Use a dedicated Generation 2 Hyper-V VM named **DST-NextGen**. Choose an external Hyper-V switch with a Windows management adapter if the VM should be on your router’s LAN. Reserve the VM’s IPv4 address on the router before forwarding game ports. You can also use **Default Switch** for a local NAT setup. Install Ubuntu Server 24.04 with hostname **dst-nextgen-lab** and an administrator named **dstlab**. Use the Microsoft UEFI Certificate Authority Secure Boot template. Give the VM enough memory for your selected Dune maps and enough disk space for game files and database backups. Use guided LVM with an ext4 root if you want DST to grow the filesystem after you enlarge its virtual disk. [Ubuntu Server downloads](https://ubuntu.com/download/server).

1. In Windows DST Setup, select **Download guest setup bundle**. DST creates the Windows SSH key and includes its public half in the ZIP.
2. Start Ubuntu and copy the ZIP to the VM with your Ubuntu administrator account. Extract the complete bundle.
3. In the extracted folder, run the guest setup with your world name and region. Setup finds the IPv4 address assigned to the active guest interface. You can pass `--address` if the guest has more than one address.

       sudo python3 SetupGuest.py --name "My NextGen world" --region "North America"

4. Follow Ubuntu's package prompts and enter your Funcom self-hosting token for this guest when asked. Setup downloads the official Steam server files and leaves the world stopped.
5. Copy the resulting `dst-nextgen-pairing.json` from the VM to Windows. In DST, select **Import the pairing file created by guest setup**, choose the file, and select **Pair NextGen**. Import only the file produced by the VM you just set up. Start the battlegroup from DST when ready.

For a prepared Hyper-V export, choose its **.vmcx** file and Hyper-V switch in Windows DST Setup, then select **Import NextGen VM**. The imported guest keeps its configured world and SSH identity.

If Hyper-V assigns a new address to a saved local VM, select NextGen and save the backend. DST checks the saved VM and verifies the SSH host identity and world at its new address. Restart the selected battlegroup to refresh its game connection address.

## Ubuntu updates

Guest setup turns off automatic Ubuntu package updates. To check for updates, run `sudo apt-get update` and then `apt list --upgradable` from the guest console. Both commands leave installed packages as they are. Apply approved updates during maintenance.

For a prepared Hyper-V export, run guest setup before exporting so the copied disk already has this policy. For an older prepared Ubuntu guest, extract the current setup bundle and run `sudo python3 runtime/ubuntu_updates.py` inside the guest to apply just the update policy.
