<div align="center">

<img src="docs/icon.png" width="112" alt="Photo Triage icon">

# Photo Triage

**Finds the near-identical photos in your Mac's Photos library and helps you keep the best one.**

### [⬇ Download for Mac](https://github.com/n8vision/photo-triage/releases/latest/download/Photo-Triage.dmg)

macOS 14 or later · Apple silicon and Intel · Checked by Apple (notarized)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/main-dark.webp">
  <img src="docs/main.webp" alt="Four similar photos of a dog. The one with open eyes is marked keep, the blinking and blurry ones are marked remove.">
</picture>

</div>

You take five shots to get one good one, and all five stay in your library for years. Photo Triage puts those five side by side, suggests which to keep, and lets you clear the rest with one key.

## Install

1. [Download **Photo-Triage.dmg**](https://github.com/n8vision/photo-triage/releases/latest/download/Photo-Triage.dmg) and double-click it.
2. Drag **Photo Triage** onto **Applications**.
3. Open it, press **Allow access to Photos**, and choose **Allow Full Access**.
4. Choose **Not now, use the free version**, or paste in an AI key.

The first look through your library takes a few minutes.

> [!TIP]
> Passing it to a friend? Send them the link to this page. If you send the file itself over WhatsApp, the Mac refuses to open the app.

<img src="docs/welcome.webp" width="560" alt="The welcome screen with one button: Allow access to Photos">

## Use it

| Button | What it does |
|---|---|
| **✓ / ✕** | Click the circle on a photo to switch between keep and remove |
| **Keep / Remove** | Accept the choice and go to the next group. Or press `return` |
| **Delete them now** | Deletes everything you marked ✕, after your Mac asks you to confirm |

**Nothing is deleted until you press Delete them now.** After that, the photos sit in Recently Deleted in Photos for 30 days. If you use iCloud Photos, they leave your other devices too.

### Look closer

Click a photo to see it large. The arrow keys move through the group, and the circle works here too.

<img src="docs/viewer.webp" width="820" alt="One photo shown large, with arrows either side and a keep circle in the corner">

### It watches your albums

Deleting a photo also takes it out of its albums. If you're about to remove a group's only photo in one of your albums, its label turns orange, and the app asks first.

<table><tr>
<td width="72%"><img src="docs/albums.webp" alt="A photo marked remove, with an orange Summer 2026 album label"></td>
<td><img src="docs/album-warning.webp" alt="A warning: Photo 1 is in your Summer 2026 album. Keep it too, Remove anyway, or Cancel."></td>
</tr></table>

### Big old videos

A few long videos often take up more space than thousands of photos. This list shows the biggest ones over a year old. Watch, then keep or remove.

<img src="docs/videos.webp" width="820" alt="A list of old videos with their sizes, and a player">

### Keyboard

| Key | Does |
|---|---|
| `↑` `↓` | Previous or next group |
| `←` `→` | Move between photos |
| `space` | Switch keep or remove |
| `return` | Accept and go to the next group |
| `⌘Z` | Undo |
| `esc` | Close the large view |

## Free or AI

| | Free | With AI |
|---|---|---|
| **Finds the groups** | ✓ | ✓ |
| **Chooses using** | Sharpness, size, and your edits, hearts and albums | Faces, blinks, timing and framing, plus your edits and albums |
| **Explains why** | Briefly | For every photo |
| **Costs** | Nothing | About 1 cent per group, paid to the AI company |
| **Photos leave your Mac** | No | Small copies do |

For AI you need your own key from one of these:
[OpenAI](https://platform.openai.com/api-keys) · [Anthropic](https://console.anthropic.com/settings/keys) · [Google Gemini](https://aistudio.google.com/apikey) · [Fireworks](https://fireworks.ai/account/api-keys)

It stops at a monthly limit, $20 unless you change it in Settings.

<img src="docs/settings.webp" width="560" alt="AI settings: key, model, how many to keep, and a monthly spending limit">

## Privacy

- **No account, no tracking, no server of ours.**
- **Free version:** finding and choosing both happen on your Mac.
- **With AI on:** for each group, the app sends the AI company you picked small copies of the photos (up to 1024 pixels), their size, whether you edited them, and **the names of your albums they're in**. Version 1.0's own screens say only the photos are sent; this list is the complete one.
- Your key is stored in your Mac's Keychain. Your choices are stored in `~/Library/Application Support/Photo Triage`.

## Good to know

- Photos are grouped when they look alike and were taken within 5 minutes of each other. You can change both in Settings.
- Shared albums are left alone.
- **Show in Photos**, and the optional tagging in Settings, make your Mac ask once whether Photo Triage may control Photos.
- To remove the app, drag it to the Trash. Delete the folder above too if you want your choices gone.

<details>
<summary><b>How it works</b></summary>

<br>

```mermaid
flowchart LR
    A[Photos library] --> B[Visual fingerprint<br>of each photo]
    B --> C[Group: alike and<br>close in time]
    C --> D{AI on?}
    D -- No --> E[Free score]
    D -- Yes --> F[AI company<br>you chose]
    E --> G[You decide]
    F --> G
    G --> H[Ready to delete]
    H --> I[Recently Deleted<br>30 days]
```

| File | What's in it |
|---|---|
| `Core.swift` | Photos access, settings, Keychain, saved files |
| `Engine.swift` | Fingerprints (Apple's Vision framework), grouping, free score, AI requests |
| `AppState.swift` | Everything the screens show and every action |
| `MainView.swift`, `App.swift` | The screens, first-open steps and Settings |

</details>

<details>
<summary><b>Build it yourself</b></summary>

<br>

You need Xcode. No other packages.

```bash
git clone https://github.com/n8vision/photo-triage.git
cd photo-triage
xcodebuild -project PhotoTriage.xcodeproj -scheme PhotoTriage -configuration Release \
  -derivedDataPath build/local CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build
open "build/local/Build/Products/Release/Photo Triage.app"
```

`release.sh` makes the signed, notarized download. It needs an Apple Developer account, so change the signing name and team in it to your own.

</details>

---

<sub>The pictures in these screenshots are illustrations, and the AI comments on them are examples.</sub>
