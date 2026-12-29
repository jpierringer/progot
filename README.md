# Clinic scorecard

A prototype scorecard for a therapy clinic. It is a web app with no build step, and it can be installed on phones and computers.

- **Reports:** overview, weekly report, compare clinicians, monthly report, bottom line
- **Enter numbers:** weekly and monthly
- **Plan:** a scratch pad for testing changes, including new hires, before committing them
- **Setup:** people and pay, targets, budget, help and backup

It opens with made-up sample numbers.

## Files

- `index.html`: the whole app
- `manifest.webmanifest`: name, colors and icons used when it is installed
- `sw.js`: lets it open without a connection
- `icons/`: icons for phones, computers and the browser tab

Keep these together. To install it, follow the steps in the app under Setup, Help and backup.

## Good to know

- Numbers are saved in the browser or installed app they are typed into. Nothing is sent anywhere, and nobody else can see them. Use the backup under Setup to move them.
- Enter totals only, never patient names.
- Don't commit real clinic data, backups or staff names to this repository.
