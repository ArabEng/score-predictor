# Score Predictor League

Free score-prediction game for friends — Premier League, LaLiga and Champions League.
3 points for the exact score, 1 point for the right result (win, draw or loss), 0 otherwise.
English and Arabic. Friends join with a name and a 4-digit PIN — no accounts needed.

Hosting: the page on **Vercel** (free Hobby plan), the data on **Supabase** (free plan).

## Set up (about 15 minutes, once)

### 1. Database — Supabase
1. Sign up at supabase.com and create a **New project** (any name, any region; save the database password somewhere).
2. Open **SQL Editor → New query**, paste everything from `supabase/setup.sql`, and press **Run**.
   - The organiser name in that file is `Alaaddin`. If you'll sign up with a different name, change it before running.
3. New query again, paste everything from `supabase/seed.sql`, **Run**. This loads all 544 fixtures.
4. Open **Project Settings → API** (or the **Connect** button) and copy:
   - the **Project URL** (`https://….supabase.co`)
   - the **publishable key** (`sb_publishable_…`) or the **anon** key. These are meant to be public.

### 2. Code — GitHub
1. Create a new repository on github.com (e.g. `score-predictor`).
2. **Add file → Upload files**, drag in everything from this folder (keep the `supabase` folder), **Commit**.
3. Open `config.js` on GitHub, tap the pencil, paste the URL and key between the quotes, **Commit**.

### 3. Website — Vercel
1. Sign up at vercel.com with your GitHub account.
2. **Add New → Project**, pick the repository, leave every setting as it is, **Deploy**.
3. You get a link like `https://score-predictor.vercel.app`.

### 4. Start playing
1. Open the link and **Join** with the organiser name (`Alaaddin`) and a PIN. You'll see the **Manage** tab.
2. Send the link to friends (the green WhatsApp button does it). They tap **Join** with a name and a PIN.

## Automatic results (optional, recommended)
`supabase/update-4-autosync.sql` makes the database fetch results, confirmed kick-off times and Champions League knockout ties from football-data.org every 10 minutes.
1. Register free at football-data.org — the API key arrives by email.
2. Put the key in place of `PASTE_YOUR_FOOTBALL_DATA_KEY` near the bottom of the file, then run it in the SQL Editor.
3. Manage shows "Auto-sync is on" with the last run. Scores use the 90-minute result; anything you type in Manage is never overwritten.

## Running the league
- **Results:** Manage → *Needs a result* → type the score → Save. Points update for everyone.
- **Kick-off times:** Manage → *Next two weeks* → set the confirmed time → Save. Until then, provisional matches lock at the earliest time they could start.
- **Forgotten PIN:** Manage → Players → type a new PIN → Reset PIN, then tell your friend.
- **Champions League knockouts:** Manage → Add a match, or paste several lines like `UCL 2027-02-16 20:00 Arsenal v Inter`.

## Rules the server enforces
- Picks are refused once a match kicks off (server clock, not the phone's).
- Nobody sees anyone else's pick until the match kicks off.
- Only the organiser can add fixtures, enter results, reset PINs or remove players.
- 5 wrong PINs locks that name for 15 minutes.

## Notes
- Supabase pauses free projects after a week with no activity; open the app (or the Supabase dashboard) during long breaks, or restore it from the dashboard if it pauses.
- Updating the app later: upload the new `index.html` to GitHub and Vercel redeploys automatically. Picks and results live in Supabase and are not touched.
