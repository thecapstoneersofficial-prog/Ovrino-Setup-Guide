# Ovrino Full App: setup and user guide

Ovrino is a rental marketplace app built in FlutterFlow, with Supabase as its backend. It has three parts:

- **Customers** rent items, book places and hire services, pay in the app and follow each booking step by step.
- **Hosts** list what they offer, accept bookings, hand things over and get paid.
- **The Master Admin console** is where you and your team run the business: approvals, support, disputes, payments, host payouts, your earnings and your team.

This package holds everything the app needs besides the FlutterFlow project you bought:

| File | What it is |
|---|---|
| `Ovrino_Full_App_Setup_Guide.pdf` | This guide as a PDF, with the source code of every file as appendices |
| `sql/1_schema.sql` | The whole database: 38 tables, 38 views, 186 server functions, security rules, 5 storage buckets, the daily payout job and 19 starter categories |
| `sql/2_seed_settings.sql` | Your commission, delivery fee, payout timing and verification rules |
| `sql/3_bootstrap_admin.sql` | Makes your account the first super admin of the Master Admin console |
| `sql/4_verify_install.sql` | A read-only check that confirms the installation is complete |
| `supabase/functions/` | 11 Edge Functions (small server programs) for checkout, booking steps, payouts, account deletion and team invitations. Their shared code is in `_shared` |
| `supabase/templates/confirm_signup.html` | The email that sends new users their 6-digit code |
| `supabase/config.toml` | Settings for deploying the Edge Functions with the Supabase CLI |
| `CHECKSUMS.txt` | SHA-256 fingerprints to confirm your files are complete and unchanged |

**Time needed:** about 45 minutes. **Cost:** nothing to start; the Supabase free plan is enough. **Experience needed:** none. You copy, paste and click; you never write code.

Every SQL file checks first and runs in a single transaction. If something is wrong, it stops with a plain-English message and changes nothing, so you can fix the cause and run it again.

---

## Before you start

### Words you will see

| Word | What it means |
|---|---|
| Supabase | Your backend: the database, sign-in, file storage and server programs. It runs in the cloud; you manage it in your browser. |
| FlutterFlow | Where the app's screens live. You test, build and publish the app there. |
| SQL Editor | A page in Supabase where you paste a file from the `sql` folder and click **Run**. |
| Edge Functions | Small server programs on Supabase. Ovrino uses them for checkout, booking steps, payouts, account deletion and team invitations. |
| Project ref | The 20-letter code in your Supabase address. In `https://abcdefghijklmnopqrst.supabase.co` it is `abcdefghijklmnopqrst`. |
| Publishable key | A public key that lets the app talk to your Supabase project. It starts with `sb_publishable_`. It is safe inside the app. |
| Super admin | The company owner's account in the Master Admin console: every section, the team and the settings. |
| Host | A person or business that lists items, places or services. |
| Customer | A person who rents and books. |

### What you need

- The Ovrino Full App project in your FlutterFlow account (you get it on purchase).
- A free Supabase account: sign up at https://supabase.com.
- An email service that sends the sign-up codes, such as Brevo (https://www.brevo.com) or Resend (https://resend.com). Both have free plans.
- Node.js, free from https://nodejs.org. You use it once, in Step 4.
- These files, unzipped on your computer.

### Keys and settings at a glance

| Value | Where you find it | Where it goes |
|---|---|---|
| Project URL | Supabase > Project Settings > Data API | FlutterFlow > Supabase settings and both API groups (Step 5) |
| Project ref | The 20 letters in your Project URL | The deploy command (Step 4) and both API groups (Step 5) |
| Publishable key | Supabase > Project Settings > API Keys | FlutterFlow > Supabase settings and both API groups (Step 5) |
| SMTP host, port, username and password | Your email service | Supabase > Authentication > SMTP settings (Step 3) |
| Email API key and sender (optional) | Your email service | Supabase > Edge Functions > Secrets (Step 4) |

Never put the **secret key** (`sb_secret_…`), the **service_role** key or your database password into FlutterFlow. Everything in FlutterFlow becomes part of the app, where anyone could read it. The Edge Functions get the secret key from Supabase automatically, on the server.

---

## Part A: Setup

Do the steps in order. Supabase and FlutterFlow sometimes rename a menu item; if a name here doesn't match exactly, pick the closest one in the same menu.

### Step 1: Create your Supabase project

1. Sign in at https://supabase.com and click **New project**.
2. Enter a name (for example `ovrino`), choose a strong database password (save it in a password manager) and pick the region closest to your customers. For the Philippines, choose **Singapore**.
3. Click **Create new project** and wait about two minutes until it is ready.
4. Open **Project Settings** (the gear icon at the bottom of the left menu) and copy three values into a note:
   - **Data API** page: the **Project URL**, for example `https://abcdefghijklmnopqrst.supabase.co`.
   - Your **project ref**: the 20 letters between `https://` and `.supabase.co`.
   - **API Keys** page: the **Publishable key** (starts with `sb_publishable_`). If your project shows only older keys, copy the **anon public** key instead; it works the same way.

   Tip: the **Connect** button at the top of the dashboard also shows the URL and the key.

Security tip: turn on two-factor sign-in for your Supabase account (your avatar > **Account preferences** > **Security**). Anyone who can sign in to your Supabase dashboard can see all of your data.

### Step 2: Install the database

1. In Supabase, open **SQL Editor** in the left menu and start a new query (**New query**, or the **+** button).
2. Open `sql/1_schema.sql` in a text editor (Notepad on Windows, TextEdit on a Mac, or VS Code). Select everything (Ctrl+A, or Cmd+A on a Mac), copy it, paste it into the SQL Editor and click **Run**.
   - It is a large file (about 9,000 lines) and takes up to a minute. It finishes with "Success. No rows returned".
   - Supabase may ask you to confirm because the file contains `drop … if exists` lines. That is expected: the file replaces its own rules as it installs. Click **Run this query**.
3. Open `sql/2_seed_settings.sql`. In the **EDIT HERE** block near the top, change any value you want. The defaults work well to start:

   | Value | Default | What it means |
   |---|---|---|
   | `commission_percent` | `10` | Your share of each completed booking, taken from the host's earnings (0 to 30) |
   | `delivery_fee` | `150` | Pesos a customer pays when they choose Delivery (0 to 10000) |
   | `delivery_fee_to` | `'owner'` | Who keeps the delivery fee: `'owner'` (the host) or `'platform'` (you) |
   | `payout_hold_days` | `3` | Days a host's earnings wait after a booking is completed, so a customer can still report a problem (0 to 30) |
   | `checkout_hold_min` | `15` | Minutes a checkout keeps the dates for a customer while they pay (5 to 120) |
   | `max_booking_days` | `90` | The longest one booking may last, in days (1 to 365) |
   | `verify_customers` | `true` | Customers need an approved ID before they can book |
   | `verify_hosts` | `true` | Hosts need an approved ID and business document before they can publish |
   | `support_email` | `''` | Optional: your support address, kept with your settings |
   | `environment` | `'production'` | Keep `'production'` for your real app |

   Rules: text goes between single quotes (`'platform'`), numbers have no quotes (`12`), and `true`/`false` have no quotes.
4. Start a new query, paste the edited file and click **Run**. It finishes with "Success. No rows returned".

Ovrino is made for the Philippines: prices in pesos (₱), dates in Manila time, and GCash, Maya and bank accounts for payouts. Payments start in **demo mode**: checkout works, but it is simulated and no money moves. "Going live" below explains how to switch on real payments.

### Step 3: Turn on the 6-digit email codes

Ovrino emails every new customer and host a 6-digit code, and nobody gets in before entering it. Set this up once.

**3a. Connect your email service (SMTP)**

Supabase's built-in mailer is only for trying things out: it sends a few emails per hour, and only to members of your Supabase team. Use your own email service:

1. Create an account with an email service such as Brevo or Resend, and verify your sender address or domain there (the service guides you).
2. Find its SMTP details:
   - **Brevo:** **SMTP & API** > **SMTP**: host `smtp-relay.brevo.com`, port `587`, the login shown there, and an **SMTP key** as the password.
   - **Resend:** host `smtp.resend.com`, port `465`, username `resend`, and an API key as the password.
3. In Supabase open **Authentication** > **Emails** > **SMTP Settings**, turn on **Enable custom SMTP** and fill in:
   - **Sender email**: an address your email service has verified, for example `no-reply@yourbusiness.com`;
   - **Sender name**: `Ovrino` (or your brand);
   - the host, port, username and password from step 2.
4. Click **Save changes**.

**3b. Ask for a code at sign-up**

1. Open **Authentication** > **Sign In / Providers**:
   - check that **Allow new users to sign up** is on;
   - open **Email** and check that **Enable Email provider** and **Confirm email** are on, and that **Email OTP Length** is `6`. Click **Save**.
2. Open **Authentication** > **Emails** > **Templates** and choose **Confirm signup**:
   - **Subject:** `Your Ovrino code: {{ .Token }}`
   - **Body:** open `supabase/templates/confirm_signup.html` in a text editor, copy everything and paste it over the current body (use the **Source** view if the editor has one).
   - Click **Save**.

   The email now shows the code (`{{ .Token }}`) instead of a link. You can change the word Ovrino to your brand name.

**3c. The Site URL**

Links in Supabase emails, such as password resets, open your **Site URL** (**Authentication** > **URL Configuration**). Set it to your web app's address once you publish the app ("Going live", part 3). Until then, password reset links don't open your app; everything else works.

### Step 4: Deploy the Edge Functions

Edge Functions are small server programs that run on Supabase. Ovrino needs them for checkout, account deletion and team invitations, so do this step even while payments are simulated. You run two commands once; you don't need to understand them.

1. Install **Node.js**: go to https://nodejs.org, download the **LTS** version and run the installer with the default options.
2. Open a terminal in the package folder (the folder that holds this guide):
   - **Windows:** open the folder in File Explorer, click the address bar, type `cmd` and press **Enter**.
   - **Mac:** open **Terminal**, type `cd ` (with a space after it), drag the folder into the Terminal window and press **Return**.
3. Sign in to Supabase from the terminal:

   ```
   npx supabase login
   ```

   - The first time, it asks to install the Supabase CLI. Type `y` and press **Enter**.
   - Press **Enter** to open your browser and sign in to Supabase. If the terminal then asks for a verification code, copy it from the browser page into the terminal.
   - The terminal confirms that you are logged in.
4. Deploy all 11 functions. Replace `YOUR_PROJECT_REF` with your project ref from Step 1:

   ```
   npx supabase functions deploy --project-ref YOUR_PROJECT_REF --use-api --no-verify-jwt
   ```

   - It takes a minute or two. You don't need Docker: `--use-api` builds the functions on Supabase's servers.
   - `--no-verify-jwt` is correct: each function checks who is calling it by itself.
5. In Supabase, open **Edge Functions**. You see 11 functions, from `account-delete` to `team-invite`.

**Optional now: emails for team invitations**

When you invite a team member, the `team-invite` function emails them a one-time code. Without the secrets below, nothing is sent: the console shows the code instead and you pass it on yourself. You can add them now or later.

1. In your email service, create an **API key**:
   - **Brevo:** **SMTP & API** > **API keys**. It starts with `xkeysib-` and is different from the SMTP key in Step 3.
   - **Resend:** **API Keys**. It starts with `re_`; you can reuse the one from Step 3.
2. In Supabase open **Edge Functions** > **Secrets**, click **Add new secret** and add each one:

   | Name | Value |
   |---|---|
   | `BREVO_API_KEY` or `RESEND_API_KEY` | The API key from step 1 |
   | `EMAIL_FROM` | A sender your email service has verified, for example `Ovrino <team@yourbusiness.com>` |
   | `APP_URL` | Optional: your web app's address, for example `https://ovrino.flutterflow.app`. The email then gets a **Join the team** button |

3. Click **Save**. The functions use new secrets right away; you don't need to deploy again.

### Step 5: Connect FlutterFlow to your Supabase project

Your copy of the app still talks to the Ovrino demo project. Point it to yours in three places.

**5a. The Supabase connection**

1. In FlutterFlow open the Ovrino project, then **Settings & Integrations** (gear icon) > **Integrations** > **Supabase**.
2. Replace the **API URL** with your Project URL, and the **Anon Key** with your publishable key from Step 1.
3. You don't need **Get Schema**: the project already knows every table. If you click it and see an error about a secret API key, ignore it; nothing changes.

**5b. The two API groups**

The app calls the database and the Edge Functions through two API groups, and both still have the demo address and key.

1. Open **API Calls** in the left menu. You see two groups: **OvrinoApi** and **OvrinoFunctions**.
2. Open the settings of **OvrinoApi** (the group itself, not a call inside it) and change:
   - **API Base URL** to `https://YOUR_PROJECT_REF.supabase.co/rest/v1/rpc`
   - the header **apikey** to your publishable key. Leave `Content-Type` as it is.

   Click **Save**.
3. Do the same for **OvrinoFunctions**:
   - **API Base URL**: `https://YOUR_PROJECT_REF.supabase.co/functions/v1`
   - header **apikey**: your publishable key.

   Click **Save**.

Every call inside a group uses the group's address and headers, so these two changes cover all of them.

**5c. Remove the demo sign-in shortcuts**

The project shows demo accounts for the Marketplace preview. They don't exist in your database, so remove them before you publish:

| Page | What to delete |
|---|---|
| **SignIn** | The widget **SignInTestProfiles**: the "Test profiles" card with Julia and Marco |
| **AdminSignIn** | The two **Set Form Field** actions under **On Page Load** (select the page, then open **Actions**). The widget **AdminRoles** (the five demo role tiles), the text **DEMO ROLES** above it, and the text at the bottom of the card that starts with "Staging demo accounts share the password" |
| **AdminTeam** | The widgets **AdminTeamDemoLogins** and **AdminTeamDemoLoginsBelow**: the "Demo logins" cards |

To delete a widget, open the page, find its name in the **Widget Tree** panel, right-click it and choose **Delete**. Optional: on **AdminSignIn**, change the line "Pick a demo role, or use your own staff account." to "Sign in with your staff account."

### Step 6: Create your first super admin

1. In Supabase open **Authentication** > **Users** and click **Add user** > **Create new user**.
2. Enter your email and a strong password (at least 8 characters), tick **Auto Confirm User**, and click **Create user**.
3. Open `sql/3_bootstrap_admin.sql`. Find the line `admin_email text := 'you@yourcompany.com';` and replace `you@yourcompany.com` with your email. Keep the single quotes.
4. Paste the file into a new SQL Editor query and click **Run**.

This works once. After that, add more super admins only in the SQL Editor, never from the app:

```sql
select public.add_super_admin('their@email.com');
select public.remove_super_admin('their@email.com', 'Left the company');
```

Everyone else joins your team by email invitation from the console (Part B, "Adding your team").

### Step 7: Check the installation

1. Paste `sql/4_verify_install.sql` into a new SQL Editor query and click **Run**.
2. You see nine rows. Every row should say **PASS**.
   - A **TODO** row names the step that is still open.
   - A **FAIL** row means `1_schema.sql` did not finish. Create a new Supabase project and start again from Step 2.

### Step 8: Run the app and try it end to end

1. In FlutterFlow click **Test** (or **Run**) at the top right. The first build takes a few minutes.
2. Tap **I already have an account**, then **Master Admin** at the top right, and sign in with the email and password from Step 6. The console opens on **Overview**.
3. Open **Platform settings** to check your commission, fees and rules.
4. Try a whole booking with two test accounts. Tip: with Gmail, `you+host@gmail.com` and `you+customer@gmail.com` both arrive in your own inbox but count as two accounts.
   1. **Host:** sign out (bottom of the console menu), go back to the welcome screen, tap **Create an account**, choose **Host**, and enter a name, a store name, the email and a password. Enter the 6-digit code from the email.
   2. **Host:** open **Account** > **Identity verification** and upload the ID photos, a selfie and a business document (any test pictures will do).
   3. **You:** sign in to the console and approve the request in **Approvals**.
   4. **Host:** open **Listings** (or **New listing** on **Today**), fill in the listing and tap **Publish**.
   5. **Customer:** create a second account with **Book**, verify it the same way and approve it in **Approvals**.
   6. **Customer:** find the listing in **Explore**, tap **Book now**, pick the dates and **Swipe to pay**. In demo mode the payment is simulated.
   7. **Host:** in **Bookings**, tap **Accept**, then **Confirm handover** when you hand it over.
   8. **Customer:** on the booking, tap **I have returned the item**. **Host:** tap **Complete inspection**. The booking is **Completed**, and the customer can **Leave a review**.

The app is ready for your first real hosts.

---

## Part B: Using the app

### The three portals

| Portal | Who | Menu |
|---|---|---|
| Customer | People who rent and book | Bottom bar: **Explore**, **Bookings**, **Saved**, **Inbox**, **Account** |
| Host | People and businesses who list | Bottom bar: **Today**, **Listings**, **Bookings**, **Inbox**, **Account** |
| Master Admin | You and your team | Side menu (a drawer on phones): **Overview**, **Users**, **Approvals**, **Admin team**, **Listings**, **Reviews**, **Bookings**, **Support desk**, **Disputes**, **Payments**, **Host payouts**, **Ovrino earnings**, **Platform settings**, **Audit log** (each role sees only its own sections) |

Customers and hosts choose their role once, at sign-up. Every screen fits phones, tablets and computers. The console is reached from the sign-in screen with the **Master Admin** button.

### Signing up and verification

1. **Create an account**: choose **Book** (customer) or **Host**, then enter a name, email and password (8 or more characters). Hosts also enter a store name.
2. **Verify email**: enter the 6-digit code from the email. **Send a new code** sends another one. An account that never entered its code cannot sign in; on the sign-in screen, **Signed up but not verified? Get a new code** helps.
3. **Identity verification** (**Account** > **Identity verification**): the front and back of an ID and a selfie, plus a business document for hosts. Your team approves or rejects it in **Approvals**. With the default settings, customers need approval before they book, and hosts before they publish.
4. **Forgot password?** on the sign-in screen emails a reset link. The link signs the person in to your web app, where they choose a new password in **Account** > **Change password**.

### Customers

- **Explore:** search and browse by category; open a listing to see photos, price, deposit, reviews and the host's store.
- **Book now:** choose the dates (and the quantity for items), then how to get it, for example **Pickup** or **Delivery**. The price is checked on the server, then **Swipe to pay**. The dates are held for 15 minutes while the customer pays.
- **Bookings:** every booking with its current step and what happens next. From a booking the customer can chat with the host, **Report a problem** and **Leave a review** when it is done.
- **Saved:** listings marked with the heart.
- **Inbox:** chats with hosts. **Alerts** collects every update.
- **Account** > **Help center:** chat with your support team or **Request a call**.

### Hosts

- **Today:** what needs attention now, with shortcuts to **New listing**, **Calendar**, **Earnings** and **Reviews**.
- **Listings:** add or edit listings: kind, category, title, photos, price (per day, night or session, for example), deposit, stock (items) and how customers get it. **Save draft** keeps it private; **Publish** shows it in Explore.
- **Bookings:** **Accept** or **Decline** new requests (a declined request is refunded in full), **Confirm handover** with photos, and **Complete inspection** with photos when it comes back.
- **Account** > **Availability calendar:** block days when the listing isn't available.
- **Account** > **Store and payout account:** the store profile and the accounts payouts go to (bank, GCash or Maya; one primary and up to two backups).
- **Account** > **Earnings and payouts:** what is on hold, what is ready and what was paid, the payout schedule (weekly or monthly) and **Pay me now**.

### Items, places and services

| Kind | How it is booked |
|---|---|
| Item (cameras, tools, gear) | The host sets a stock from 1 to 50. Several customers can book the same dates until every unit is taken. |
| Place (rooms, venues, spaces) | Booked whole: one booking per day. |
| Service (photography, cleaning, lessons) | One booking per day. |

**The steps of a booking:**

1. The customer pays. The booking waits for the host (**requested**). Unanswered requests expire and are refunded.
2. The host accepts. They agree on the time in chat.
3. Handover: the host confirms it with photos. The booking is **active**.
4. Return: on the last day the customer taps **I have returned the item** (for a place, **I have checked out**). The host checks it and completes the inspection with photos, and the deposit goes back.
5. **Completed.** The customer can leave a review, and the host's earnings start their hold.

For a service, the provider marks the session as done and the customer confirms it, or reports a problem. For a place, check-in and check-out take the place of handover and return.

### Money

- **The customer pays** the listing's price for the booking (for example the daily price times the days, times the quantity for items), plus the delivery fee if they chose Delivery, plus the host's deposit. Customers pay no service fee.
- **Your commission** (10% by default) comes out of the host's share when a booking is completed. Bookings keep the rate they were made with.
- **The deposit** goes back to the customer after the host's inspection.
- **Host payouts:** the host's share waits `payout_hold_days` (3 by default) after completion, so a customer can still report a problem. An open dispute freezes it. After the hold, it is paid on the host's schedule (weekly on Mondays, monthly on the 1st) by the daily payout job (00:15 Manila time), or when the host taps **Pay me now**.
- **Demo mode:** payments, refunds and payouts are simulated and marked as such; no money moves.
- **Live mode:** customers pay through your payment provider. Host payouts are recorded as **processing** until your finance team sends the money and confirms it in **Host payouts**.

### The Master Admin console

#### Roles

| Role | Sections it opens |
|---|---|
| Super admin | Every section, including **Admin team**, **Platform settings** and **Audit log**, and withdrawing your earnings |
| Operations | Overview, Users (and suspending accounts), Approvals, Listings, Bookings, Support desk, Disputes |
| Finance | Overview, Bookings, Payments (and refunds), Host payouts, Ovrino earnings |
| Support agent | Users, Bookings, Support desk, Disputes |
| Content moderator | Users, Listings, Reviews |

The app shows each role only its own sections, and the database checks every action again, so hiding a section is never the only protection.

#### Sections

| Section | What you do there |
|---|---|
| Overview | Bookings, sales, your commission and new members for this week, month, quarter or year, compared with the period before, with charts, top categories and top hosts |
| Users | Every customer and host. Open a person to see their profile, verification, bookings or listings, and suspend or reactivate the account |
| Approvals | Identity and business documents waiting for review. Open the files, then approve or reject |
| Admin team | Invite team members, see pending invitations, remove access (super admin only) |
| Listings | Every listing. Flag, remove or restore one |
| Reviews | Reviews by host, then by product. Hide or restore one |
| Bookings | Every booking with its timeline. Operations can change a booking's status with a reason |
| Support desk | Chats and call requests from the Help center. Assign a ticket, reply, log calls and close it |
| Disputes | Problems reported on bookings. Resolve them, with a refund where needed |
| Payments | Every payment and refund per host |
| Host payouts | Balances per host, **Pay now**, pausing or resuming a host's payouts with a reason, and confirming transfers in live mode |
| Ovrino earnings | Your commission, the company account it goes to, and withdrawals |
| Platform settings | Commission, fees, holds, verification rules and other settings. Changes apply right away |
| Audit log | Every console action: who, what, when and why |

#### Adding your team

1. A super admin opens **Admin team**, enters the person's email, picks a role (**Operations**, **Finance**, **Support agent** or **Content moderator**) and clicks **Send invitation**.
2. The person gets an email with a one-time code. If you haven't set up the invitation emails (Step 4), the console shows the code; send it to them yourself.
3. The person opens the app, goes to **Master Admin** > **Invited to the team?**, signs in or creates an account **with the invited email**, and enters the code.

The code works only for the invited email, expires after 7 days and locks after 5 wrong tries. To remove someone, open **Admin team** and remove their access with a reason; it is kept in the audit log. Super admin is never offered in invitations: super admins are added only in the SQL Editor (Step 6).

---

## Going live

Do these when you are ready for real customers.

### 1. Real payments

Ovrino supports **PayMongo** (for businesses in the Philippines: cards, GCash, Maya and online banking) and **Stripe** (for countries Stripe supports). You need a business account with the provider; Ovrino ships no keys.

1. Create the provider account and finish its business verification. Turn on the payment methods you want.
2. In Supabase > **Edge Functions** > **Secrets**, add:

   | Name | Value |
   |---|---|
   | `PAYMENT_PROVIDER` | `paymongo` or `stripe` |
   | `PAYMONGO_SECRET_KEY` or `STRIPE_SECRET_KEY` | Your secret key. Start with a test key (`sk_test_…`) |
   | `PAYOUT_ENCRYPTION_KEY` | Protects saved payout account numbers. Create one in your terminal with `node -e "console.log(require('crypto').randomBytes(32).toString('base64'))"` and keep a backup: without it, saved account numbers can't be read |
   | `APP_DEEP_LINK` | Optional: for example `ovrino://payment-return`, so customers land back in the mobile app after paying |

3. Add a webhook, so the provider can tell Ovrino when a payment succeeds:
   - **PayMongo:** URL `https://YOUR_PROJECT_REF.supabase.co/functions/v1/payments-webhook?provider=paymongo`, events `checkout_session.payment.paid` and the refund events. Save the secret it returns as `PAYMONGO_WEBHOOK_SECRET`.
   - **Stripe:** Dashboard > **Developers** > **Webhooks**, URL `https://YOUR_PROJECT_REF.supabase.co/functions/v1/payments-webhook?provider=stripe`, events `checkout.session.completed`, `checkout.session.async_payment_succeeded`, `checkout.session.async_payment_failed`, `checkout.session.expired`, `refund.created`, `refund.updated`, `refund.failed`, `payout.paid`, `payout.failed` and `payout.canceled`. Save its signing secret (`whsec_…`) as `STRIPE_WEBHOOK_SECRET`.
4. Switch the app to live payments in the SQL Editor:

   ```sql
   select public.admin_update_setting('payment_mode', '"live"');
   ```

5. Make a test booking with the provider's test payment (Stripe test card `4242 4242 4242 4242`, any future date and CVC). When it works, replace the test keys with your live keys.

To go back to simulated payments, run the same line with `'"demo"'`.

### 2. Invitation emails

Add the email secrets from Step 4 ("Optional now: emails for team invitations"), then invite yourself on a second email address to check that it arrives.

### 3. Publish the app

1. **Web app:** in FlutterFlow open **Settings & Integrations** > **Web Publishing**, choose your address and click **Publish**.
2. In Supabase > **Authentication** > **URL Configuration**, set **Site URL** to that address (for password reset links).
3. Add or update the `APP_URL` secret with the same address (for the **Join the team** button in invitations).
4. **Phone apps:** FlutterFlow's mobile deployment publishes to the App Store and Google Play; see FlutterFlow's documentation for the store accounts you need.

### 4. Final check

Run this in the SQL Editor. Every row should say `true` in the **ok** column:

```sql
select * from public.go_live_check();
```

Test bookings made in demo mode stay in your history, marked as simulated. If you'd rather launch with an empty database, install a fresh Supabase project for launch (Part A again) and keep the first one as your test copy, with `environment` set to `'staging'` in `2_seed_settings.sql`.

---

## Customising

- **Colours and fonts:** FlutterFlow > **Theme Settings**. Every screen uses the theme, so one change updates the whole app.
- **Logo, images and illustrations:** FlutterFlow > **Media Assets**.
- **App name, icon and splash screen:** FlutterFlow > **Settings & Integrations** > **App Details** and **App Assets**.
- **Your brand in emails:** the code email is in `supabase/templates/confirm_signup.html` (paste it again as in Step 3b). The invitation email is in `supabase/functions/team-invite/email.ts` (deploy again as in Step 4).
- **Categories:** Supabase > **Table Editor** > `categories`. Rename one, or set `is_active` to `false` to hide it.
- **Settings:** commission, fees, holds and verification rules: **Platform settings** in the console, or run `2_seed_settings.sql` again.
- **Server rules:** the tables, functions and security policies in `1_schema.sql` match this version of the app. If you change them, test every flow again.

---

## Troubleshooting

| Problem | Fix |
|---|---|
| `1_schema.sql`: "Ovrino is already installed, or these tables already exist" | The project is not empty. Create a new Supabase project and run it there. |
| `1_schema.sql` stops with another error | Nothing was created. Check that you copied the whole file (its last line is `commit;`), then run it again in a new query. |
| `2_seed_settings.sql`: "… must be between …" | Correct that value in the EDIT HERE block and run the file again. |
| `3_bootstrap_admin.sql`: "Replace you@yourcompany.com …" | Put your email between the quotes (Step 6.3). |
| `3_bootstrap_admin.sql`: "No account uses …" | Create the user first (Step 6.1) with exactly the same email. |
| `3_bootstrap_admin.sql`: "has not confirmed its email" | Recreate the user with **Auto Confirm User** ticked. |
| `3_bootstrap_admin.sql`: "A super admin already exists" | Use `select public.add_super_admin('their@email.com');` for more super admins. |
| The sign-up email doesn't arrive | Check the spam folder and the SMTP settings (Step 3a), and that the sender is verified in your email service. After many tests in a row, Supabase may pause emails for a while (**Authentication** > **Rate Limits**). |
| The email has a link instead of a code | Replace the **Confirm signup** template (Step 3b). |
| "Signed up but not verified" or can't sign in after signing up | Enter the code. On the sign-in screen, **Signed up but not verified? Get a new code** sends a new one. |
| The console doesn't open after signing in | Sign in through the **Master Admin** button. Check that the account is a super admin or a team member: `4_verify_install.sql`, row 9. |
| Screens stay empty or show errors | FlutterFlow still points to the demo project. Check Step 5a and both API groups in Step 5b, then run the app again. |
| Checkout fails | Deploy the Edge Functions (Step 4) and check the **OvrinoFunctions** base URL (Step 5b). |
| A customer can't book, or a host can't publish | Approve their documents in **Approvals**, or turn off the rule in `2_seed_settings.sql`. |
| Invitations show a code instead of sending an email | Add `BREVO_API_KEY` or `RESEND_API_KEY` and `EMAIL_FROM` (Step 4). If the provider refuses an email, the console shows its reason. |
| A password reset link opens the wrong address | Set the **Site URL** to your published web app ("Going live", part 3). |
| `npx` is not recognized | Install Node.js (Step 4.1), then open a new terminal window. |
| The deploy command says you are not logged in, or can't find the project | Run `npx supabase login` again, and check the project ref. |

## Verifying your download

`CHECKSUMS.txt` lists a SHA-256 fingerprint for every file. To check one on Windows, run `certutil -hashfile sql\1_schema.sql SHA256`; on macOS or Linux, `shasum -a 256 sql/1_schema.sql`. The result must match the list.

## Third-party notices

**Swipe to pay** uses the open-source package slide_to_act 2.0.2 (https://pub.dev/packages/slide_to_act), Copyright (c) 2020 Salvatore Giordano, MIT License.

## Support

Questions or stuck on setup? Email **thecapstoneers.official@gmail.com**.
