# Clinic scorecard

A prototype scorecard for a therapy clinic. It is a web app with no build step, and it can be installed on phones and computers.

- **Reports:** overview, weekly report, compare clinicians, monthly report, bottom line
- **Enter numbers:** weekly and monthly, by hand or imported from a spreadsheet
- **Plan:** a scratch pad for testing changes, including new hires, before committing them
- **Settings:** people and pay, targets, budget, users, help and backup

It opens with made-up sample numbers.

## Files

- `index.html`: the whole app
- `manifest.webmanifest`: name, colors and icons used when it is installed
- `sw.js`: lets it open without a connection
- `icons/`: icons for phones, computers and the browser tab
- `db/`: database tables and access rules, run once on a new Supabase project, in number order

Keep these together. To install it, follow the steps in the app under Settings, Help and backup.

## Good to know

- Without signing in, numbers stay in the browser or installed app they are typed into.
- After signing in, numbers are saved to the clinic's shared database. Joining is by invite only. Owners see everything. Managers never see pay, expenses or profit. Front desk staff see no dollar amounts. Clinicians see only their own weekly report, without dollar amounts.
- The key in `index.html` is Supabase's publishable key, which is meant to be public. The access rules in `db/` protect the data. Never commit a secret key or an invite link.
- Enter totals only, never patient names.
- Don't commit real clinic data, backups or staff names to this repository.
