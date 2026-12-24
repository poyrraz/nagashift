<p align="center"><img src="docs/icon.png" width="128" alt="NagaShift icon: a mouse with glowing side buttons in a gold frame"></p>

<h1 align="center">NagaShift</h1>

<p align="center">Shift, Ctrl, Option and Cmd with the side buttons of your <b>Razer Naga V2 HyperSpeed</b>, on a Mac.<br>
12 side buttons become up to 60 key bindings.</p>

<p align="center"><a href="https://github.com/poyrraz/nagashift/releases/latest"><b>Download for macOS 11 or later</b></a></p>

![Without NagaShift, Shift + side button 1 arrives as a plain 1. With NagaShift it arrives as Shift + Mouse Button 6.](docs/how-it-works.png)

macOS treats the side buttons as a second keyboard, so Shift held on your real keyboard often gets lost. NagaShift sends them as real mouse buttons (6 to 17) instead, and those work with every modifier key.

## Why NagaShift?

- **Made for one problem.** Open it, turn it on, done. There are no profiles or rules to learn.
- **Works over Bluetooth.** The 2.4 GHz receiver is supported too, but not tested yet.
- **Sets up World of Warcraft for you.** Pick your action bars, copy one command, paste it into chat.
- **Private.** No network code, no key logging, no account, no updates in the background. It opens only the Naga, not your keyboard.
- **Only runs when you want.** It never starts by itself, and quitting it leaves nothing running.
- **Leaves the mouse alone.** Nothing is written to the mouse's memory, so it works as before on other computers.
- **Leaves cleanly.** One button removes the app, its settings and its permissions.
- **Open.** All the code is in one file that you can read and build yourself.


## The app

<table><tr>
<td width="50%"><img src="docs/window.png" alt="NagaShift window: status, permissions, World of Warcraft action bars and the uninstall button"></td>
<td valign="top">

**The window** opens from the Dock icon or with Settings.

- **On / Off** at the top. When it is off, the side buttons type 1 to = again.
- **Permissions**, each with a button that opens the right page.
- **World of Warcraft**: choose an action bar for each key.
- **Uninstall** and **About** at the bottom.

Closing the window does not quit the app.

</td></tr></table>

**The menu bar** shows the state at a glance: a solid mouse means on, an outlined mouse means off.

![Menu bar menu with On, Off, Settings, About and Quit, shown in both states](docs/menu-bar.png)

You can also right-click the Dock icon for On and Off.

## Install

Download **NagaShift.dmg** from [Releases](https://github.com/poyrraz/nagashift/releases/latest) and open it.

![Step 1: drag NagaShift to Applications. Step 2: click Done. Step 3: click Open Anyway.](docs/install.png)

1. Drag NagaShift onto **Applications**, then open it from there.
2. macOS says it could not check the app. Click **Done**, not Move to Trash.
3. Open **System Settings > Privacy & Security**, scroll down to Security, click **Open Anyway** and enter your Mac password. The button stays for about an hour after step 2.

![Steps 4 and 5: allow Input Monitoring and Accessibility. Step 6: quit and reopen NagaShift.](docs/permissions.png)

4. Allow NagaShift under **Input Monitoring**.
5. Allow NagaShift under **Accessibility**.
6. **Quit NagaShift and open it once more.** macOS only applies the permissions to a fresh start. The window reminds you in red:

<p align="center"><img src="docs/first-launch.png" width="420" alt="NagaShift window on first launch, with the reopen reminder in red"></p>

To check that it works, press side button 1 in TextEdit. While NagaShift is on, it types nothing.

### Why does macOS warn me?

Apple only checks apps from developers who pay for a yearly membership. NagaShift is a free project without one, so Apple has not checked it. The warning does not mean that something bad was found, but it does not mean that the app is safe either. Only continue if you downloaded it from this page.

You do not have to take the app on trust. It is built by [GitHub's own servers](.github/workflows/release.yml) from the code you see here, and GitHub signs a proof of that. With the [GitHub CLI](https://cli.github.com) you can check your download:

```
gh attestation verify NagaShift.dmg -R poyrraz/nagashift
```

### Why does it need these permissions?

| Permission | Why |
|---|---|
| Input Monitoring | To see which side button of the Naga you press |
| Accessibility | To send a mouse button in place of that press |

### Build it yourself instead

This avoids the warning, because the app is compiled on your own Mac. Download `nagashift.sh`, read it, then run this in Terminal:

```
bash ~/Downloads/nagashift.sh
```

If macOS asks for Apple's command line tools, install them and run the command again. Then continue with step 4.

## World of Warcraft

![Side button 1 uses slot 1 of Action Bar 1. Shift + side button 1 uses slot 1 of Action Bar 2.](docs/action-bars.png)

1. In the NagaShift window, choose an action bar for the side buttons alone and with Shift, Ctrl, Option or Cmd.
2. Click **Copy Command**.
3. Paste it into WoW chat while out of combat and press Return.

WoW saves the bindings, so you only do this once. The command replaces what those keys did before. NagaShift does not touch the game itself: it only puts the text on your clipboard.

In other games, bind the side buttons in the game's own settings. The game has to accept mouse buttons above 5.

## Update

Uninstall the old version first, then install the new one. macOS sees each version as a new app and asks for the permissions again.

## Uninstall

Open the NagaShift window and click **Uninstall NagaShift…**. It removes the permissions and settings file and moves the app to the Trash. Dragging the app to the Trash yourself leaves its entries in the permission lists.

From Terminal, this does the same and checks that nothing is left:

```
bash ~/Downloads/nagashift.sh uninstall
```

## Troubleshooting

- **Quit NagaShift before you change its permissions.** If you turn a permission off while it is running, the side buttons may stop responding. Quit it and open it again.
- **Side buttons dead after a crash:** open NagaShift again, or turn the mouse off and on.
- **Permissions are on, but it still does not work:** the entry may belong to an older version. Remove NagaShift from both lists with the - button and add it again.
- **Not working after a macOS update:** check both permissions, then uninstall and reinstall.

## License

[MIT](LICENSE). Made by [poyrraz](https://github.com/poyrraz).

The pictures on this page are drawings of the app, so details can look a little different on your Mac. Not affiliated with or endorsed by Razer or Blizzard.
