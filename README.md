# Order System (temporary order capture while the ERP is down)

- Supabase project: `order-system` (ref `lvqovzjzaqeblgeamxkq`, us-west-1, AT org)
- Front end: `index.html` (single static file, already configured with the project URL and publishable key)
- Edge function: `admin-users` (admins create users / set passwords)
- Migrations: `supabase/migrations/` (applied in order). `0014_quotes.sql` (quotes) is not applied to the live database yet.

## Rules enforced in the database
- Salespeople see and edit only their own orders, until an admin marks the order "entered in ERP".
- Admins see everything, mark/unmark ERP entry (with the ERP order number), restore deleted orders, manage users.
- Nothing is hard-deleted: deletes set `deleted_at`. DELETE/TRUNCATE on orders and lines raise an error.
- `audit_log` records every insert, edit, delete, restore and ERP mark with who, when, before and after (JSON). It is append-only.
- Order numbers are sequential from 1001.

## Quotes (cotizaciones)
- Salespeople create quotes with the same lines as an order, plus an optional "valid until" date and the same pickup/delivery field. Same visibility and audit rules as orders.
- "Convertir en pedido" creates a new order dated today with the quote's customer, delivery, lines and prices (through `save_order`), links it to the quote and freezes the quote. The order notes get "Cotización #N".
- The conversion is logged once, visible in both the quote's and the order's history.

## Re-keying into the ERP
Orders tab → filter "Not yet in ERP" → Export CSV (order lines) → enter each order → open it → "Mark entered in ERP" with the ERP number.

## Hosting
Any static host works (Netlify drop, GitHub Pages, Supabase Storage public bucket), or open the file directly in a browser.
Recommended in Supabase dashboard: Authentication → Sign In / Providers → turn off "Allow new users to sign up",
and enable leaked password protection. New self-signups are inactive and can't do anything anyway.
