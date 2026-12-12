# Cloth POS — Version 6

Mobile-first wholesale cloth, tailoring and garment POS built with Next.js 14, React 18, TypeScript and Supabase PostgreSQL.

## Included modules
- Dashboard with local static illustrations and raw/finished stock summaries.
- Raw fabric, garment variants (style + size + colour), vendors, tailors and customers.
- Bulk purchases, cloth issues to tailors, partial/final tailor returns and garment sales.
- 80mm thermal and A4 customer receipts.
- Shop receipt settings.
- Vendor and customer outstanding balances calculated from transaction totals minus amounts paid.
- Email/password Supabase login form (no browser prompt).
- Delete action on transaction/master lists. Database triggers reverse stock for purchase, tailor issue, tailor return and sale deletes when safe. Foreign-key and stock checks prevent unsafe deletion.
- Supabase membership allow-list: an authenticated user is not authorized until added to `shop_members`.

## Environment variables
Copy `.env.example` to `.env.local`:

```env
NEXT_PUBLIC_SUPABASE_URL=https://YOUR-PROJECT.supabase.co
NEXT_PUBLIC_SUPABASE_ANON_KEY=YOUR_SUPABASE_PUBLISHABLE_OR_ANON_KEY
```

Never expose the Supabase `service_role` key in a browser environment or any `NEXT_PUBLIC_` variable.

## Supabase setup (new project)
1. Create a Supabase project.
2. In Supabase SQL Editor, run the complete `supabase/schema.sql` file.
3. In Supabase Authentication, create the shop owner's email/password account.
4. Copy that user's UUID from Authentication > Users.
5. In SQL Editor, authorize that owner (replace the UUID):

```sql
insert into public.shop_members(user_id, role, enabled)
values ('PASTE_AUTH_USER_UUID_HERE', 'owner', true);
```

6. Add the two public environment variables to `.env.local` and restart the development server.
7. Sign in through the Cloth POS login page.

## Existing Version 5 database upgrade
1. Take a Supabase database backup first.
2. Run the full updated `supabase/schema.sql` in SQL Editor. It is designed to be re-runnable and adds the Version 6 membership table and safer stock triggers while replacing the earlier broad authenticated-user policies.
3. Existing accounts will be denied access until explicitly added to `shop_members`. Add the shop owner as shown above. Add other approved accounts as `staff` only if required:

```sql
insert into public.shop_members(user_id, role, enabled)
values ('STAFF_AUTH_USER_UUID', 'staff', true);
```

## Run locally

```bash
npm install
npm run dev
```

Open http://localhost:3000. For a production build:

```bash
npm run build
npm start
```

## Stock rules
- Purchases add raw cloth meters.
- Tailor issues subtract raw cloth meters.
- Tailor returns add unused cloth meters and finished garment pieces to the selected SKU.
- Sales subtract pieces from the selected garment SKU.
- Purchase, issue, return and sale edits/deletes performed directly in Supabase are guarded by stock triggers. The app currently exposes delete, not edit, actions. A delete is rejected when it would make stock negative or invalidate a related transaction.
- Do not manually change stock columns to correct transactions. Correct the source transaction through its supported operation.

## Balances
Vendor outstanding is calculated as purchases total minus purchase amounts paid. Customer outstanding is calculated as sales total minus sale amounts paid. This release displays balances; a separate subsequent-payment ledger (recording multiple later payments against an old invoice) is not included yet.

## Production limitations and verification
Version 6 improves login, membership-based RLS, payment input validation and stock reversal. It is not a substitute for testing against your own Supabase project. Before live use, verify the SQL migration on a backup/staging project and test purchases, issues, partial returns, final returns, sales, deletes, print layouts and role access with sample data. The UI currently has create and delete workflows; record editing and a full payment-history ledger are not included. Configure Supabase Auth email/password settings and Vercel environment variables for your deployment.
