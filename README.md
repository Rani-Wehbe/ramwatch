# ramwatch

Tiny macOS RAM + swap monitor. One bash script, zero dependencies.

- polls `vm_stat` (active + wired + compressed) + `sysctl vm.swapusage` every 5 seconds
- alerts when RAM used crosses configured thresholds (default 10 / 12 / 14 GB on a 16 GB Mac)
- **big red alert on any swap growth** (re-arms when swap drops)
- prints to stdout and appends to `~/.ramwatch.log` (easy to watch over SSH)
- optional macOS Notification Center banner (no sound)

## Usage

```sh
./ramwatch.sh            # live monitor
./ramwatch.sh --status   # one-shot current usage
./ramwatch.sh --help
```

Stop with `Ctrl-C`.

## Config

Edit `config.json` next to the script (or set `RAMWATCH_CONFIG=/path/to/config.json`):

```json
{
  "interval_seconds": 5,
  "ram_warn_gb": 10,
  "ram_high_gb": 12,
  "ram_critical_gb": 14,
  "swap_growth_mb": 0,
  "log_file": "~/.ramwatch.log",
  "notify": true
}
```

- `swap_growth_mb`: `0` means alert on any growth.
- `notify`: `false` to disable Notification Center banners.
- `log_file`: `""` to disable file logging.

## tmux / SSH

Run it in tmux:

```sh
tmux new -s ramwatch './ramwatch.sh'
```

From another SSH session:

```sh
tail -f ~/.ramwatch.log
```

## Handy aliases

```sh
mkdir -p ~/bin
ln -sf /path/to/ramwatch.sh ~/bin/ramwatch
printf '%s\n' 'alias ramlog="tail -f ~/.ramwatch.log"' >> ~/.zshrc
```

Then:

```sh
ramwatch --status
ramwatch
ramlog
```

## Notes

- macOS only (uses `vm_stat` and `sysctl vm.swapusage`).
- "Used" is `active + wired + compressed` from `vm_stat` (close to Activity Monitor / btop "used"). "Wired" is also shown for reference. Adjust thresholds in `config.json` for your machine.
- Swap alerts are edge-triggered: any growth triggers once, then re-arms when swap decreases.
