-- Opaque signed classification receipts. No message or exclusion text is stored.
create table public.coach_filter_receipts(
  user_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  coach_id text not null check(coach_id in ('training','planning')),
  token text not null check(token~'^[a-f0-9]{64}$'),
  primary key(user_id,coach_id,token)
);
alter table public.coach_filter_receipts enable row level security;
revoke all on public.coach_filter_receipts from anon,authenticated;
grant select,insert on public.coach_filter_receipts to authenticated;
create policy own_filter_read on public.coach_filter_receipts for select to authenticated using(user_id=(select auth.uid()));
create policy own_filter_insert on public.coach_filter_receipts for insert to authenticated with check(user_id=(select auth.uid()));
