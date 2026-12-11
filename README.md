# Order System (temporary order capture while the ERP is down)

- Supabase project: `order-system` (ref `lvqovzjzaqeblgeamxkq`, us-west-1, AT org)
- Front end: `index.html` (single static file, already configured with the project URL and publishable key)
- Edge function: `admin-users` (admins create users / set passwords)
- Migrations: `supabase/migrations/` (applied in order 0001-0003)

## Rules enforced in the database
- Salespeople see and edit only their own orders, until an admin marks the order "entered in ERP".
- Admins see everything, mark/unmark ERP entry (with the ERP order number), restore deleted orders, manage users.
- Nothing is hard-deleted: deletes set `deleted_at`. DELETE/TRUNCATE on orders and lines raise an error.
- `audit_log` records every insert, edit, delete, restore and ERP mark with who, when, before and after (JSON). It is append-only.
- Order numbers are sequential from 1001.

## Re-keying into the ERP
Orders tab → filter "Not yet in ERP" → Export CSV (order lines) → enter each order → open it → "Mark entered in ERP" with the ERP number.

## Hosting
Any static host works (Netlify drop, GitHub Pages, Supabase Storage public bucket), or open the file directly in a browser.
Recommended in Supabase dashboard: Authentication → Sign In / Providers → turn off "Allow new users to sign up",
and enable leaked password protection. New self-signups are inactive and can't do anything anyway.
