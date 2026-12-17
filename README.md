# Carteo

Carteo is a browser-based editor for interactive presentations. The public site is hosted on GitHub Pages; Supabase provides email/password authentication and persistent data.

The workspace includes customizable starter templates for interactive presentations, creative portfolios, and product launches.

New accounts include a display name shown in the administrator account list and presentation ownership labels. From the account menu, update your display name and profile photo. The editor also includes precise position and size controls, card alignment, layer ordering, text, images, interactive zones, and decorative shapes. Text supports multiple fonts, emphasis, and alignment; cards have coordinated color palettes, gradient backgrounds, and selectable presentation transitions. PDF exports include decorative shapes and text styling.

## Configure the backend

1. Create a Supabase project.
2. Open **SQL Editor**, paste and run the current [`supabase/setup.sql`](supabase/setup.sql). If you already use Carteo, run this updated script again to add profile display names and photos and backfill existing accounts; it keeps presentation data.
3. In **Authentication → Providers → Email**, keep the Email provider enabled and disable **Confirm email** for immediate sign-in after registration.
4. In **Project Settings → API**, copy the project URL and the public anon/publishable key into `config.js`:

   ```js
   window.CARTEO_CONFIG = {
     supabaseUrl: "https://YOUR-PROJECT.supabase.co",
     supabaseAnonKey: "YOUR-PUBLIC-ANON-OR-PUBLISHABLE-KEY"
   };
   ```

   The anon/publishable key is intended for browser use. Never put a `service_role` or secret key in this file.
5. Deploy the changed `config.js` and `index.html` to GitHub Pages.
6. Create the first account in Carteo using a real email address. In Supabase **SQL Editor**, promote that account to the initial administrator, replacing `you@example.com`:

   ```sql
   update public.profiles
   set role = 'admin'
   where email = lower('you@example.com');
   ```

   After that, administrators can manage roles in Carteo's **Administration** screen.
7. For password recovery emails to reach users, configure custom SMTP in Supabase **Project Settings → Authentication → SMTP Settings** and add `https://gt400-studio.github.io` to **Authentication → URL Configuration → Redirect URLs**.

## Access rules

- Users can read and edit their own presentations.
- Administrators can see every account and presentation. The administration screen is read-only for other users' presentations.
- A presentation marked as shared can be viewed by anyone with its link. Its linked images are readable only while referenced by a shared presentation.
- Role changes are checked by a database function; the last administrator cannot demote themself or be removed.
- Users can change their password while signed in or request a reset link by email. Password recovery requires working SMTP delivery in Supabase.

Passwords are handled by Supabase Auth and are never stored in Carteo tables or source files.
