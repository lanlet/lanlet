# Lanlet desktop

On Linux x64 extract the portable archive and run ./Launch-Lanlet. On Windows x64 open the independently built EXE. The management interface runs locally. The Home, Discover, Device and Settings pages manage installed packages, nearby devices, sharing and launch settings. A fresh source build starts with an empty library. Import a .lanlet file in Device, or provide authorized packages to the builder. Windows uses the system browser. Linux discovery uses Avahi; remembered credentials use the desktop Secret Service.

The launchers use Lanlet's default profile and registration names. For independent testing alongside an existing installation use a separate OS account. Independent Windows builds require separate publisher signing if distributing a signed EXE. The accompanying LICENSE, THIRD-PARTY-NOTICES.txt and Flutter-LICENSE.txt give the relevant notices.


## Back up, migrate or uninstall

1. Turn off **Start automatically at sign-in** before quitting or moving the program. On Windows choose **Quit Lanlet** in the notification area. On Linux stop the foreground Host with Ctrl+C. If you installed a systemd user service for this copy, run its original `./lanlet-service uninstall` before removing its program folder.
2. Back up the old library. The defaults are `%LOCALAPPDATA%\Lanlet` on Windows and `~/.lanlet` on Linux. A standalone Windows CLI defaults to `%USERPROFILE%\.lanlet`. If you set `--data` or `LANLET_DATA`, use that directory.
3. Windows users can delete the EXE or its extracted program directory and the generated `%LOCALAPPDATA%\LanletRuntime` cache. Linux users can remove the extracted program directory. Remove the saved data folder only if you want to erase the library and node identity. Old Linux Secret Service passwords and site data in your usual browser are managed there. Delete your own shortcuts, backups, exported files and downloaded installers separately if desired. Operating system logs remain under system control.

If migrating to a 0.6.2 single-file portable build, stop both copies and copy the old data directory’s **contents** into an empty `lanlet_data` beside the new executable. Keep your old profile until you have verified the new library. For that edition, turning off sign-in startup, quitting Lanlet and closing its browser windows lets you back up or delete its executable and adjacent data directory together. [Instructions by installed version](https://lanlet.org/en/docs/#uninstall)
