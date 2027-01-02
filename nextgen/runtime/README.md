# NextGen lab runtime

Run only as the provisioning admin inside the isolated `dst-nextgen-lab` Linux guest. The lab layout is `~/nextgen-world/{official,runtime,state}`. Steam app 4754530 supplies the official images and world template. Podman uses local names, storage and a dedicated bridge. No Docker daemon or second DST web app runs here.

The `database` phase creates a new owned database, installs the official schema and imports the stock partition catalogue. The `connections` phase starts only the two message brokers. The `start` phase verifies guest memory and a disposable slot 1 token before it launches Director, Text Router, Overmap, Hagga Basin and Gateway. The `status` phase reports owned process state and recent map readiness without exposing tokens, login secrets or player identities.

Small template, migration and component adapters reuse the proven rules in the separate DST Docker implementation. NextGen uses its own Podman orchestration and keeps the runtime independent from that application.

## Windows lifecycle preview

The Windows Server Overview can select a paired lab world. The local profile supplied through `DUNE_NEXTGEN_PREVIEW_PROFILE` enables controls with `"control": true` and references an existing SSH key. Its sibling `nextgen-known_hosts` pins the guest. A lifecycle request carries the expected world ID and an optional partition ID. Windows and the guest both check the world identity before applying changes.

Deploy the runtime scripts and Python modules together under the root-owned `/opt/dst-nextgen-preview` directory, including `native-game.sh` and `migration-job.py`. Put the lab guest's current address in the root-owned `endpoint` file. The SSH principal uses `ssh-control` as its forced command and may run only `control-root` with no command-line arguments. Scheduled battlegroup restarts wait for active backups, then disconnect all players. Automatic idle map stops still require fresh zero-player reports. Map Lifecycle stores Keep Warm preferences and optional memory limits in the paired world's state directory. Keep Warm starts selected optional maps with the battlegroup by default, subject to guest memory admission. If sequencing is enabled for the world, wait for Overmap and Hagga Basin first, then wait for each optional map to be game-ready before starting the next, with Deep Desert last. A reported optional-map startup error advances the sequence. Slow loading has no readiness deadline. Pairing and recovery after a guest address change are manual in this preview.


The existing VM-hosted Live Map uses atlas_control.py and atlas_adapter.py in the paired guest runtime. Windows uploads the shipped Atlas bundle when the operator enables the helper. The guest checks the bundle against the shipped manifest before running it. The collector listens privately on guest loopback and the authenticated Windows app serves its renderer and map resources. The guest keeps snapshots and preferences when the operator removes the helper. Update the bundled manifest and guest trust digest together with tools/atlas/update-manifest.py.
