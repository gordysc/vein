# Local browsing journeys

Use a logged-in Apple silicon Mac with the [build prerequisites](../README.md)
and Xcode's Python 3. Run commands from the checkout root. Only loopback
requests are needed. The fixture uses two temporary ports on 127.0.0.1.
The ports give separate origins for web storage. Cookies are shared across
ports, so the demo session cookie is scoped to `/desk/`.

Run `python3 -B tests/journeys/test_sites.py -v` to check the servers alone.
This checks redirects, accepted and rejected forms, cookie requirements,
the attachment and logout revocation. It does not exercise Vein.

## Desktop checklist

Use a disposable macOS account with an empty Vein profile and an empty
download directory. Do not enter credentials. Start
`python3 -B tests/journeys/sites.py` and keep it running.

1. Open the printed URL in Vein. Click **Sign in with demo identity**.
   Check that the new tab gets focus and shows a different port. Type
   `demo` into the form and press Return. The tab should close and focus
   should return to Inventory with **notebook** and **3** in separate columns.
2. Play the silent quarter-second WAV and check that the controls respond.
   Click **View report**. Check that the address ends in `#report`, scroll
   up with the trackpad, then scroll back down.
3. Choose **Save CSV**. Check the native destination prompt, save
   `vein-report.csv` in the disposable directory and check for two lines,
   `item,count` and `notebook,3`. Choose **Sign out**. Confirm **Signed out**,
   then revisit `/desk/` on that port and check that Inventory stays inaccessible.

Quit Vein, press Control-C in the fixture terminal and discard the test account.
