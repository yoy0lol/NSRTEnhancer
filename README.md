# NSRT Enhancer

Enhancements for [Northern Sky Raid Tools](https://www.curseforge.com/wow/addons/northernskyraidtools). Works as a companion addon — NSRT is untouched, this extends it.

Four modules, each toggleable:

- **Past Reminders** — keeps past-due lines on your NSRT personal reminder note visible (greyed out) instead of deleting them; highlights the next upcoming reminder's timer in yellow. Works during live encounters and Timeline → Play Preview.
- **On Deck** — a new cooldown icon panel. Center icon is the active countdown, upcoming cooldowns stack to the left (smaller + faded), and "use now" cooldowns stack to the right (all glowing) for a configurable linger time. Horizontal or vertical layout. Optionally hides NSRT's own icon/bar/text displays so this becomes your sole cooldown UI.
- **Voice** — per-source TTS voice overrides. Different Windows voices for personal reminders vs raid-assigned reminders. Plus a volume boost that layers simultaneous SpeakText calls for louder output beyond the API's 100 cap.
- **On You** — DBM-driven full-screen flash alert. Live-enumerates DBM's spell library per raid tier; you pick which spells you want a flash for and write the custom message each one shows ("Go to orange", "Stand still", etc.). Auto mode covers anything you haven't explicitly opted in to.

## Installation

Requires:

- [Northern Sky Raid Tools](https://www.curseforge.com/wow/addons/northernskyraidtools) — hard dependency.
- [DBM (Deadly Boss Mods)](https://www.curseforge.com/wow/addons/deadly-boss-mods) — only for the **On You** module. The rest of the addon works without it.

Install via your addon manager of choice (CurseForge, Wago) or drop the `NSRTEnhancer` folder into `Interface\AddOns\`.

## Slash commands

| Command | What it does |
| --- | --- |
| `/nse` | Toggle the config window. |
| `/nse timeline` (or `/nse tl`) | Toggle NSRT's Timeline window. |
| `/nse reset` | Reset the config window and the On Deck frame position to screen center. |
| `/nse clear` | Clear the active NSRT personal reminder (equivalent to NSRT's "Clear Reminder" button). |
| `/nse mute` | Hide NSRT's personal reminder note. |
| `/nse unmute` | Restore NSRT's personal reminder note. |
| `/nse help` | List the commands above. |

## License

MIT. Bundled Poppins fonts under the SIL Open Font License 1.1.

## Feedback

File an issue on GitHub or ping in the NSRT Discord.
