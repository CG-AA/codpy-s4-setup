Stage USB-serial drivers here for OFFLINE install (optional).
============================================================

setup.ps1 installs any *.inf it finds under this folder (recursively) via
`pnputil /add-driver <inf> /install` before trying any download.

When to use:
  - Your workshop network can't reach WCH (CH340) reliably. WCH has no stable direct
    download URL, so the script can't fetch the CH340 driver automatically.

What to drop here:
  - CH340 (WCH):  extract CH341SER and put CH341SER.INF (+ its .SYS/.CAT) here,
                  e.g.  drivers/CH340/CH341SER.INF
  - CP210x:       optional — the script auto-downloads the Silicon Labs VCP zip,
                  but you can stage it here too if you prefer.

If this folder is empty, the script downloads CP210x from Silicon Labs and falls back to a
guided manual install for CH340.
