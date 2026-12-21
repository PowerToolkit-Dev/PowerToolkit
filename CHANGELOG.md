## 0.4.3
- update now shows changes before installing.
- New command: update -Check


## 0.4.4
- if you dont like an update type in update -revert before closing your terminal to revert. or if terminal is already closed, then please go use this command; filescan *.ps1 "$env:LOCALAPPDATA\PowerToolkit\backup"
- please type in filescan -h to see all new switches for the command

## 0.4.4.5
- Ironed out update issue, now shows dropped and added scripts.
- Update -#### where #### is a version number you would like to install
- Update -h shows the commands

## 0.4.5
- Installation now works with just install.bat No need for the whole folder
- Filescan is faster, smarter, and even more switches
- Uninstall is even cleaner with PATH restoration

## 0.4.6
- Basic Functionality Updates
- Update.ps1 now updates install.ps1 and install.bat files

## 0.5.0
- All redundant aliases to filescan.ps1 are removed
- Shortform for filescan.ps1 is now simply f.ps1
- -o switch for filescan.ps1 now allows users to specify location. Type 'f -h' for help
- Update.ps1 now allow you to choose which updates to download, however some scripts depend on others. If there is an error where the user chooses a script that needs another to download, retype 'update', and tick the box for the script it needs
- Update -v now displays the version of the toolkit
- Sysaudit now has additional features, switches, and a to do list. Added a version number, use -v switch for that
- Battery has been revamped, added a switch that allows to show Windows battery app. No help switch here tho, its simple enough
- Overview now is redesigned, adjusted battery and sysaudit tabs on it too, and a new 'clear' switch that removes all links that lead nowhere

## 0.5.1
- On.ps1 allows inline commands, rather than the brief flashes of windows opening. Also, it accurately reports what the system says regarding the effect of the command
- Sysadmin now reports on the status of sudo, whether its on or off
- Printer.ps1 makes a debut. Allows for the clearing of the printer spool, ping printers, clear cache, and much more troubleshooting needs

## 0.5.2
- Added gui.ps1. A graphical interface front end. It is not a new application, but a wrapper over the toolkit that allows user to run the same commands, but easier. It softens the learning curve