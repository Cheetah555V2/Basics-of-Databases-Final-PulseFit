# D1. PulseFit requirements

PulseFit is a gym chain in Dubai with 8 locations. Members hold memberships (monthly, yearly or class pack), trainers run classes with limited capacity, and members check in at the door with a card.

**(A)** marks our assumption. The brief gives the 8 locations, the three membership types and 30,000 door check-ins per day.

## 1. Users and what they do

| User | What they do |
|---|---|
| Member | Buys or renews a membership, books and cancels classes, checks in, views attendance |
| Trainer | Sees their schedule and class roster, marks attendance |
| Front desk | Registers members, sells memberships, issues and blocks cards |
| Location manager | Schedules classes, sets capacity, reviews fill rate, no-shows and peak hours |
| Head office | Sets plans and prices, reviews churn, class popularity and weekly check-in analytics |
| Door reader (system) | Checks whether a card may enter and records every swipe |

## 2. Data we must store

| Data | Main contents |
|---|---|
| Location | Name, address |
| Member | Name, phone, email, join date, app login (optional) |
| Card | Card number, member, active or blocked |
| Membership plan | Type (monthly, yearly, class pack), price, duration, number of classes |
| Membership | Member, plan, price paid, start date, end date, classes left (packs only) |
| Trainer | Name, contact details, app login |
| Class type | Name, for example yoga or spin |
| Class session | Location, class type, trainer, start, end, capacity |
| Booking | Session, member, membership used, status (booked, cancelled, attended, no-show), time booked, cancelled and marked (latest only) |
| Check-in | Card, location, time, result (allowed or denied), reader event ID |
| Staff | Name, role (front desk, location manager or head office), location (empty for head office), app login |

## 3. Business rules (A)

1. A membership works at all 8 locations. Prices are in AED; times are reported in Asia/Dubai.
2. Monthly and yearly memberships include gym entry and unlimited classes. A booking uses one of these first, and a class pack only if there is none.
3. A class pack is valid for the duration of its plan. It opens the door while it has classes left, or on the day of a booked class.
4. A member can book only before the class starts, with a membership that is valid on the class date. A booking takes one class from a pack.
5. A member can cancel only before the class starts, and the class returns to their pack. A cancelled class can be booked again while it has free places; the old booking record is reused. A no-show does not get it back.
6. The trainer marks attendance. A booking still unmarked after the class ends becomes a no-show.
7. A member has at most one active card. A lost card is blocked before a new one is issued.
8. Waiting lists and payment processing are out of scope.
9. Everyone who logs in sees only what their job needs (5.4). A member books and cancels only through the booking functions.

## 4. The 8 questions the database must answer

| # | Question | How we define it (A) |
|---|---|---|
| Q1 | Which of today's classes have free places? | Today's classes not yet started, where capacity minus active bookings is above zero |
| Q2 | What did a member attend in the last 30 days? | Classes attended, with gym visits (allowed check-ins) listed separately |
| Q3 | What is the class fill rate per trainer? | Non-cancelled bookings divided by capacity, over past classes |
| Q4 | Whose membership expires in 7 days? | End date from today to 7 days ahead, with no follow-on membership already bought |
| Q5 | What are the peak check-in hours per location? | Allowed check-ins grouped by location and hour of day |
| Q6 | What is churn per month? | Members whose membership ended in the month (by date, or a pack used up) and who had no other valid membership then or in the next 30 days. Recent months are provisional |
| Q7 | What is the most popular class type per location? | The type with the most non-cancelled bookings |
| Q8 | How many no-shows does each member have? | Number of bookings with status no-show |

**Critical write:** the last place in a class goes to exactly one member, and a class pack never goes below zero, even when many members book at the same moment.

## 5. Non-functional needs

### 5.1 Volume

| Item | Number | Working |
|---|---|---|
| Check-ins | 30,000 rows/day, about 11 million/year | Given, counted as entries (A); 3,750 per location per day |
| Members with a valid membership (A) | About 100,000 | 75% visit in a given week, about 2.8 times each, giving 210,000 check-ins a week |
| Class sessions (A, worst case) | 240 per day | 8 locations × 30 classes |
| Class places (A, worst case) | 7,200 per day | 240 sessions × 30 places |
| Bookings (A, worst case) | 7,200 per day, about 2.6 million/year, plus cancelled ones | Every place filled |
| Storage (A) | Check-ins about 4.4 GB per year with indexes; bookings about 1.0 GB; total about 5.4 GB | Rows × about 200 bytes × 2 for indexes: 11 million check-ins = 4.4 GB, 2.6 million bookings = 1.0 GB (200 bytes is a safe round number) |

### 5.2 Load and response time (A)

| Operation | Peak target | Response time (95%) | Working |
|---|---|---|---|
| Check-in writes | 10 per second | Under 300 ms, including the door decision | A busiest hour with 25% of the day is about 2 per second; we allow 5 times that |
| Booking writes | 50 per second | Under 500 ms | Chosen burst target for popular classes opening; the daily average is 0.08 per second |
| Reads | 50 per second | Under 500 ms | 60,000 app views (20% of members, 3 each) plus 30,000 door lookups average about 1 per second |
| Weekly analytics | A few users | Under 10 seconds | Used by management, not at the door |

### 5.3 Freshness, availability and access (A)

| Need | Target |
|---|---|
| Booking a place, pack balance, door decision | Immediate: read from the main database at the moment of the write or swipe |
| List of today's free places | At most 5 seconds old; the booking itself checks again |
| Expiry and churn reports | At most 1 day old |
| Weekly check-in analytics | Refreshed every night, so at most 24 hours old |
| Availability | 99.9% while gyms are open. If the database is unreachable, staff admit members by hand and readers send stored swipes later |
| History | Raw check-ins kept for 2 years in PostgreSQL; the DuckDB copy of check-ins (no names, contact details or card numbers; a person key instead) and memberships kept longer |
| Privacy | Contact details only for front desk and managers; trainers see roster names; analytics files hold no names, phone, email or card numbers. They hold person_key, a keyed hash (HMAC) of the member id that cannot be turned back into the member without a secret kept outside the file. The DuckDB file is opened by head office only (a file permission, not enforced by the database). The rest is enforced in the database, see 5.4 |

### 5.4 Who may see and change what (A)

Enforced in the database (row level security), so a bug in the app cannot show more than a person's job allows. People log in with Supabase Auth; the door reader and the nightly job are systems with their own roles.

| Who | Sees | Changes |
|---|---|---|
| Member | Own member row, cards, memberships, bookings and check-ins; the whole timetable and trainer names | Books and cancels own classes, only through the booking functions |
| Trainer | Roster of own classes (member names only, no phone or email); own trainer row | Marks attendance in own classes |
| Front desk, location manager | All members and cards, with contact details; bookings and check-ins of own gym | Front desk: registers members, sells memberships, issues and blocks cards. Manager: schedules classes and sets capacity at own gym |
| Head office | Memberships, bookings and check-ins of all gyms; no contact details | Plans and prices, locations, class types, staff |
| Door reader, nightly job (systems) | Reader: no table access; it asks `door_check(card number)` and gets allowed or denied, so it sees no cards, memberships, bookings or names. Job: a view of check-ins with the location and person_key; no right on check_in, card or member | Reader stores every swipe; one sent again is stored once. Job: nothing |

Limits we accept (A): the DuckDB file is protected by where it is stored, not by the database; whoever holds both the file and the secret key (the job, a database admin) could link a person_key to a member by trying member ids, and changing the key breaks the link to older history; counting by membership plan needs plan_id in the view, which is not built; the cards themselves are not in the copy, so questions about blocked cards are answered in PostgreSQL, and the card table keeps no block date or reason; front desk and managers see all members of every gym, not only their own; all readers share one role; a login that is both member and staff gets both sets of rights; the database owner adds trainers.

## 6. What must never happen

1. A class has more active bookings than its capacity.
2. A class pack goes below zero.
3. A member holds two active bookings for the same class.
4. A trainer is scheduled for two classes at the same time.
5. The door automatically admits an expired membership or a blocked card.
6. A recorded swipe is lost, or counted twice when a reader sends it again.
7. A person sees or changes data their job does not allow, for example a trainer reading a member's phone or a member changing a pack.

## 7. What this means for the design

| Requirement | Design consequence |
|---|---|
| Never overbook, never below zero | One transaction that conditionally updates the class and the pack, backed by constraints |
| 11 million check-ins a year | Index by time, and by card and time; consider monthly partitions; a nightly copy of the last 7 days into DuckDB |
| Analytics up to 24 hours old | DuckDB on a nightly copy of check-ins is enough; real-time analytics is not needed |
| Readers send swipes again | A unique reader event ID |
| Access by job (5.4) | Row level security on every table, a view for the columns a policy cannot hide, booking through functions, own roles for the door reader and the job (`D2_3_rls.sql`) |
| About 1 read a second | PostgreSQL for all live data, DuckDB only for check-in analytics; compare the options in the ADR |
