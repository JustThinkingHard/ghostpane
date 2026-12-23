# Microsoft Store submission

What to enter in Partner Center for Ghostpane.

## Properties

- Category: Utilities & tools
- Privacy policy: <https://github.com/JustThinkingHard/ghostpane/blob/main/docs/privacy.md>
- Website: <https://github.com/JustThinkingHard/ghostpane>
- Support: <https://github.com/JustThinkingHard/ghostpane/issues>
- Price: free

## Listing, English

**Short description**

Use this PC's monitor as a wireless extra display for your Mac.

**Description**

Ghostpane turns the monitor of your PC into an extra display for your Mac, over your local network and without a cable.

This app is the PC side. You also need the free Ghostpane app on a Mac with Apple Silicon and macOS 14 or later: https://github.com/JustThinkingHard/ghostpane/releases

How it works:
1. Open Ghostpane on the PC. It waits for your Mac.
2. Open Ghostpane on the Mac and choose your PC.
3. Type the code shown on the PC. You only do this once.

The Mac then has a real extra display: drag windows to it as you would with any monitor. It uses the resolution and refresh rate of your PC's main monitor. Press Q or Esc on the PC to close it.

The picture is encrypted and stays on your local network. No account, no advertising, no data collection.

The Mac app relies on a private macOS feature, which a macOS update may break. Ghostpane is open source. It is not affiliated with Apple or Microsoft.

**Features**

- Matches your monitor's resolution and refresh rate
- Finds your PC on the network by itself
- Pairs with a six-digit code, encrypted connection
- Reconnects after sleep
- Light: waits quietly in the notification area

**Search terms:** second screen, extend display, wireless monitor, mac, external monitor

## Listing, French

**Description courte**

Utilisez l'écran de ce PC comme écran supplémentaire sans fil pour votre Mac.

**Description**

Ghostpane transforme l'écran de votre PC en écran supplémentaire pour votre Mac, par votre réseau local et sans câble.

Cette application est la partie PC. Il faut aussi l'application gratuite Ghostpane sur un Mac avec puce Apple et macOS 14 ou plus récent : https://github.com/JustThinkingHard/ghostpane/releases

Comment ça marche :
1. Ouvrez Ghostpane sur le PC. Il attend votre Mac.
2. Ouvrez Ghostpane sur le Mac et choisissez votre PC.
3. Tapez le code affiché sur le PC. Une seule fois suffit.

Le Mac dispose alors d'un véritable écran supplémentaire : faites-y glisser vos fenêtres comme sur n'importe quel moniteur. Il utilise la définition et la fréquence de l'écran principal du PC. Appuyez sur Q ou Échap sur le PC pour le fermer.

L'image est chiffrée et reste sur votre réseau local. Pas de compte, pas de publicité, aucune collecte de données.

L'application est en anglais. Sur le Mac, elle s'appuie sur une fonction privée de macOS, qu'une mise à jour peut casser. Ghostpane est open source, et n'est affilié ni à Apple ni à Microsoft.

**Fonctionnalités**

- S'adapte à la définition et à la fréquence de votre écran
- Trouve votre PC tout seul sur le réseau
- Appairage par code à six chiffres, connexion chiffrée
- Se reconnecte après la mise en veille
- Léger : attend discrètement dans la zone de notification

**Termes de recherche :** second écran, écran étendu, moniteur sans fil, mac, écran externe

## Why runFullTrust is needed

> Ghostpane is a classic desktop app (.NET Framework, Windows Forms). It listens for a TCP connection from the user's Mac on the local network, reads the mode of the main monitor, and starts the bundled video player (mpv) as a child process to show the received picture full screen. This needs runFullTrust. The app does not ask for administrator rights.

## Notes for certification

> Ghostpane shows the extra display of a Mac on this PC, so the full feature needs a Mac with Apple Silicon running the companion app: https://github.com/JustThinkingHard/ghostpane/releases
>
> Without a Mac, you can check that the app opens its window, shows "Ready for your Mac" with the PC's name, address and monitor, stays in the notification area once the window is closed, and quits from its notification area menu. The firewall rule in the manifest lets the Mac reach the app on the local network. No account is needed.
>
> The package includes mpv (https://mpv.io), an unmodified open source video player under the GPL, with its licence and a link to its source code in the mpv folder.
