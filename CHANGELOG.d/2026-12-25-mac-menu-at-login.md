### Mac: the OSRA menu starts by itself (#628)
- macOS starts the menu when somebody logs in and again when it ends. The daemon starts it anew when it stops answering.
- A change in what the Mac can do reaches the parent app within about a minute instead of up to 15.
- The install script for the test Mac puts the menu's start file in place. The uninstall script removes it.
