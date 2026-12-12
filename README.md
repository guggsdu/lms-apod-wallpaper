# ApodWallpaper – NASA picture of the day as clock wallpaper

A Lyrion Music Server plugin with a SqueezePlay applet that shows NASA's
*Astronomy Picture of the Day* (APOD) as the background of the clock on the
Squeezebox Touch and Squeezebox Radio. Optionally, the picture title is
translated into your language for the caption, either by a local language model
(Ollama) or by Google Gemini.

- Tap the screen (Touch) or press the knob (Radio) to show the caption without
  closing the clock. A second press behaves as usual (opens the menu; if the
  device is off, it switches on).
- Overview page with the current picture and history:
  `http://<lyrion-server>:9000/apodwallpaper/`

## Installation

1. In Lyrion go to *Settings → Plugins* and add this URL under additional
   repositories at the bottom of the page:
   `https://raw.githubusercontent.com/guggsdu/lms-apod-wallpaper/main/repo.xml`
2. Tick "NASA wallpaper (APOD)", save and restart Lyrion.
3. On each Squeezebox: *Settings → Advanced → Applet Installer →
   NASA wallpaper (APOD)* and install it. The device restarts afterwards.

On its first start the applet sets the screensaver for "stopped" and "off" to
the clock with transparent background. If a device is deselected in the
plugin settings, the applet restores the previous values.

## Settings (plugin)

| Setting | Default |
|---|---|
| Picture source (APOD address) | `https://science.nasa.gov/wp-json/wp/v2/apod-basic` (NASA's APOD API, no key needed) |
| Website fallback if the API does not answer | on |
| Caption language | language of the Lyrion server; "English" keeps NASA's original title |
| Translation service | Ollama; alternatively Google Gemini or none |
| Ollama address / model | `http://localhost:11434`, `qwen2.5:7b` |
| Gemini API key / model | empty (free key: https://aistudio.google.com/apikey), `gemini-flash-latest` |
| Devices showing the wallpaper | all Touch/Radio |
| Fetch times (up to 4) | 06:15, 18:15 |
| Wallpaper brightness | 70 % |
| Caption display time | 20 s |

Without translation, or if the service fails, the original English title is
used as caption. Changing the language or the service re-translates the current
caption. On Gemini's free tier Google may use the submitted texts (only the
public picture titles) to improve its services.

## How it works

- `ApodWallpaper/` – the plugin (Perl). Fetches the picture (API, otherwise
  the APOD website), translates the title (Ollama or Gemini), scales the picture per device type
  with `Image::Scale` and serves `info.txt`, the pictures, the overview page and
  the applet ZIP under `/apodwallpaper/`. It offers the applet to the devices'
  Applet Installer.
- `applet/ApodWallpaper/` – the SqueezePlay applet (Lua). Fetches `info.txt`
  and the picture from the connected Lyrion server, crops and dims it and draws
  the caption itself.

## Releasing a new version

1. Bump the version in `ApodWallpaper/install.xml` (plugin) and/or
   `APPLET_VERSION` (applet).
2. Run `./build.sh`. It creates `dist/ApodWallpaper-<version>.zip` and
   updates `repo.xml`.
3. Commit and push `repo.xml`, then create the GitHub release `v<version>`
   with the ZIP from `dist/` attached.

## Support

Questions, feedback and bug reports: [announcement thread in the Lyrion forums](https://forums.lyrion.org/forum/user-forums/3rd-party-software/1846225-announce-apodwallpaper-nasa-picture-of-the-day-as-clock-wallpaper), or open an issue here on GitHub.

## License

MIT – see [LICENSE](LICENSE). Copyright (c) 2026 guggsdu.
