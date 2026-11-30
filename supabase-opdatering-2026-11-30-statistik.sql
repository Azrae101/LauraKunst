-- One-time update, 30 November 2026: visitor statistics. Paste into Supabase, SQL Editor, and click Run.
-- Safe to run more than once.
--
-- How it counts, without cookies and without storing anyone's IP address:
--  * Every page view sends the page, where the visitor came from (only the site name, e.g. instagram.com),
--    the kind of device (mobil / tablet / computer) and the language. Nothing is saved in the browser.
--  * To count visitors (not only page views) the database makes a code from the IP address + browser +
--    a random "salt" for today. Only the code is saved. The salt is thrown away when the day is over, so
--    afterwards nobody can work back from the code to an IP address, and the same person counts as a new
--    visitor tomorrow. (The same method as Plausible and other cookie-free statistics tools.)
--  * Page views older than 400 days are deleted automatically.
--  * Only people in "admins" can read the statistics (on ordrer.html).
--  * Visits from a device where someone has logged in to ordrer.html are saved with own = true. They are
--    left out of all the numbers and only shown in "Dine egne besøg (test)", to check that counting works.

create table if not exists page_views (
  id        bigint generated always as identity primary key,
  at        timestamptz not null default now(),
  day       date not null,                -- Danish date
  path      text not null,                -- e.g. /prints.html
  referrer  text,                         -- the other site's name, e.g. instagram.com (null = typed in / unknown)
  device    text,                         -- mobil / tablet / computer
  lang      text,                         -- da / en
  visitor   text not null                 -- today's code, see above
);
alter table page_views add column if not exists own boolean not null default false;   -- Laura's own visits
create index if not exists page_views_day on page_views (day);
alter table page_views enable row level security;
revoke all on page_views from anon, authenticated;

create table if not exists stats_salt (
  day  date primary key,
  salt text not null
);
alter table stats_salt enable row level security;
revoke all on stats_salt from anon, authenticated;

-- Called by every page (js/site.js). Ignores bots and anything that does not look like a page on the site.
drop function if exists track_view(text, text, text, text);   -- the first version, without p_own
create or replace function track_view(p_path text, p_ref text default null, p_device text default null, p_lang text default null,
                                      p_own boolean default false)
returns void language plpgsql security definer set search_path = public as $$
declare
  d   date := (now() at time zone 'Europe/Copenhagen')::date;
  hdr json := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::json;
  ip  text := trim(split_part(coalesce(hdr ->> 'x-forwarded-for', hdr ->> 'x-real-ip', ''), ',', 1));
  ua  text := coalesce(hdr ->> 'user-agent', '');
  s   text;
  v   text;
begin
  if ua = '' or ua ~* '(bot|crawl|spider|slurp|preview|headless|lighthouse|facebookexternalhit|embedly|python|curl|wget)' then return; end if;
  if p_path is null or p_path !~ '^/[A-Za-z0-9._/-]{0,60}$' then return; end if;

  insert into stats_salt (day, salt) values (d, md5(random()::text || clock_timestamp()::text || random()::text))
    on conflict (day) do nothing;
  delete from stats_salt where day < d;             -- yesterday's salt is gone for good
  select salt into s from stats_salt where day = d;
  v := md5(s || '|' || ip || '|' || ua);

  -- one visitor can't fill the table: at most 300 page views a day
  if (select count(*) from page_views where day = d and visitor = v) >= 300 then return; end if;

  insert into page_views (day, path, referrer, device, lang, visitor, own) values (
    d,
    p_path,
    nullif(left(lower(regexp_replace(coalesce(p_ref, ''), '[^A-Za-z0-9.-]', '', 'g')), 80), ''),
    case when p_device in ('mobil', 'tablet', 'computer') then p_device end,
    case when p_lang in ('da', 'en') then p_lang end,
    v,
    coalesce(p_own, false));
end $$;

-- The statistics for ordrer.html: the last p_days days (1 to 365), and the same number of days before that
-- (to compare with). A "visitor" is one person on one day, so 30 days = the sum of each day's visitors.
-- p_path (e.g. '/index.html'): "daily", "hours" and "recent" only for that page. The rest is always the whole site.
drop function if exists admin_stats(integer);   -- the first version, without p_path
create or replace function admin_stats(p_days integer default 30, p_path text default null) returns json
language plpgsql security definer set search_path = public as $$
declare
  today date := (now() at time zone 'Europe/Copenhagen')::date;
  n     integer := least(greatest(coalesce(p_days, 30), 1), 365);
  since date := today - (n - 1);
  prev  date := since - n;
  pth   text := nullif(trim(coalesce(p_path, '')), '');
begin
  if not is_admin() then raise exception 'NOT_ADMIN'; end if;
  delete from page_views where day < today - 400;

  return json_build_object(
    'days', n,
    'today', (select json_build_object('views', count(*), 'visitors', count(distinct visitor))
                from page_views where not own and day = today),
    'total', (select json_build_object('views', count(*), 'visitors', count(distinct day::text || visitor))
                from page_views where not own and day >= since),
    'before', (select json_build_object('views', count(*), 'visitors', count(distinct day::text || visitor))
                from page_views where not own and day >= prev and day < since),
    'daily', (select json_agg(json_build_object('day', g.d::date, 'views', coalesce(x.views, 0), 'visitors', coalesce(x.visitors, 0)) order by g.d)
                from generate_series(since, today, interval '1 day') as g(d)
                left join (select day, count(*) as views, count(distinct visitor) as visitors
                             from page_views where not own and day >= since and (pth is null or path = pth) group by day) x on x.day = g.d::date),
    -- time of day (Danish time), 0 to 23
    'hours', (select json_agg(json_build_object('hour', h, 'views', coalesce(x.views, 0), 'visitors', coalesce(x.visitors, 0)) order by h)
                from generate_series(0, 23) as h
                left join (select extract(hour from at at time zone 'Europe/Copenhagen')::int as hr, count(*) as views,
                                  count(distinct day::text || visitor) as visitors
                             from page_views where not own and day >= since and (pth is null or path = pth) group by 1) x on x.hr = h),
    -- the latest 50 page views: when, which page, from where, which device (nothing about the person)
    'recent', (select coalesce(json_agg(x), '[]'::json) from (
                select at, path, referrer, device from page_views
                 where not own and (pth is null or path = pth) order by at desc limit 50) x),
    'pages', (select coalesce(json_agg(x), '[]'::json) from (
                select path, count(*) as views, count(distinct day::text || visitor) as visitors
                  from page_views where not own and day >= since group by path order by 3 desc, 2 desc limit 12) x),
    'referrers', (select coalesce(json_agg(x), '[]'::json) from (
                select referrer, count(distinct day::text || visitor) as visitors
                  from page_views where not own and day >= since group by referrer order by 2 desc limit 12) x),
    'devices', (select coalesce(json_agg(x), '[]'::json) from (
                select device, count(distinct day::text || visitor) as visitors
                  from page_views where not own and day >= since group by device order by 2 desc) x),
    'langs', (select coalesce(json_agg(x), '[]'::json) from (
                select lang, count(distinct day::text || visitor) as visitors
                  from page_views where not own and day >= since group by lang order by 2 desc) x),
    -- Laura's own visits (test): the latest 20, and how many today. Not counted anywhere else.
    'own', json_build_object(
      'today', (select count(*) from page_views where own and day = today),
      'recent', (select coalesce(json_agg(x), '[]'::json) from (
                  select at, path, referrer, device from page_views where own order by at desc limit 20) x))
  );
end $$;

revoke execute on function track_view(text, text, text, text, boolean) from public;
grant execute on function track_view(text, text, text, text, boolean) to anon, authenticated;
revoke execute on function admin_stats(integer, text) from public, anon;
grant execute on function admin_stats(integer, text) to authenticated;
