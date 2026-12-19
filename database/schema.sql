-- Incolla tutto nel SQL Editor di Supabase ed esegui.
create extension if not exists unaccent with schema extensions;
create extension if not exists http with schema extensions;

create table profiles(
  id uuid primary key references auth.users on delete cascade,
  name text not null,
  role text not null default 'player' check (role in ('admin','player')),
  created_at timestamptz default now());

create table movies(
  id bigint generated always as identity primary key,
  status text not null default 'draft' check (status in ('draft','active','closed')),
  tmdb_id int unique,
  max_attempts int not null default 10,
  created_at timestamptz default now());
create table movie_answers(movie_id bigint primary key references movies on delete cascade, title text not null, aliases text[] not null default '{}');
create table movie_clues(id bigint generated always as identity primary key, movie_id bigint not null references movies on delete cascade, position int not null, content text not null, unique(movie_id, position));
create table movie_details(movie_id bigint primary key references movies on delete cascade, year int, director text, cast_list text, plot text, poster_url text, genres text, runtime int, notes text);
create table attempts(id bigint generated always as identity primary key, movie_id bigint not null references movies on delete cascade, user_id uuid not null default auth.uid() references profiles, guess text not null, is_correct boolean not null, created_at timestamptz default now());
create table solves(movie_id bigint references movies on delete cascade, user_id uuid references profiles on delete cascade, attempts_used int not null, points int not null, solved_at timestamptz default now(), primary key(movie_id, user_id));

create function is_admin() returns boolean language sql stable security definer set search_path=public as
$$ select exists(select 1 from profiles where id=auth.uid() and role='admin') $$;

create function handle_new_user() returns trigger language plpgsql security definer set search_path=public as
$$ begin insert into profiles(id,name) values(new.id, left(coalesce(nullif(trim(new.raw_user_meta_data->>'name'),''), split_part(new.email,'@',1)), 24)); return new; end $$;
create trigger on_auth_user_created after insert on auth.users for each row execute function handle_new_user();

-- Codice di invito: CAMBIA il testo qui sotto PRIMA di eseguire lo script.
-- Non caricare questo file su GitHub: contiene il codice e il token TMDB.
create table app_settings(key text primary key, value text not null);
alter table app_settings enable row level security; -- nessuna policy: leggibile solo dalle funzioni server
insert into app_settings values ('invite_code', 'CAMBIA-QUESTO-CODICE');
-- Token TMDB (API Read Access Token): sostituiscilo PRIMA di eseguire lo script.
insert into app_settings values ('tmdb_token', 'INSERISCI-IL-TOKEN-TMDB');

create function check_invite() returns trigger language plpgsql security definer set search_path=public as $$
begin
  if lower(trim(coalesce(new.raw_user_meta_data->>'invite_code',''))) <> lower((select value from app_settings where key='invite_code')) then
    raise exception 'Codice di invito non valido';
  end if;
  return new;
end $$;
create trigger check_invite_code before insert on auth.users for each row execute function check_invite();

-- RLS
alter table profiles enable row level security;
alter table movies enable row level security;
alter table movie_answers enable row level security;
alter table movie_clues enable row level security;
alter table movie_details enable row level security;
alter table attempts enable row level security;
alter table solves enable row level security;

create policy p_read on profiles for select to authenticated using (true);
create policy p_adm on profiles for all to authenticated using (is_admin()) with check (is_admin());
create policy m_read on movies for select to authenticated using (status<>'draft' or is_admin());
create policy m_adm on movies for all to authenticated using (is_admin()) with check (is_admin());
-- risposte e indizi: SOLO admin (i player passano dalle funzioni sotto)
create policy a_adm on movie_answers for all to authenticated using (is_admin()) with check (is_admin());
create policy c_adm on movie_clues for all to authenticated using (is_admin()) with check (is_admin());
create policy d_adm on movie_details for all to authenticated using (is_admin()) with check (is_admin());
create policy t_read on attempts for select to authenticated using (user_id=auth.uid() or is_admin());
create policy s_read on solves for select to authenticated using (true);

create function norm(t text) returns text language sql stable set search_path=public,extensions as
$$ select regexp_replace(lower(unaccent(coalesce(t,''))),'[^a-z0-9]','','g') $$;

-- Stato del quiz per l'utente corrente: indizi sbloccati = errori + 1
create function get_puzzle(p_movie_id bigint) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare m movies; n int; s solves; fin boolean;
begin
  select * into m from movies where id=p_movie_id and (status<>'draft' or is_admin());
  if not found then raise exception 'Quiz non trovato'; end if;
  select count(*) into n from attempts where movie_id=m.id and user_id=auth.uid() and not is_correct;
  select * into s from solves where movie_id=m.id and user_id=auth.uid();
  fin := s.movie_id is not null or n>=m.max_attempts or m.status='closed' or exists(select 1 from giveups where movie_id=m.id and user_id=auth.uid()) or is_admin();
  return jsonb_build_object('id',m.id,'status',m.status,'max_attempts',m.max_attempts,
    'solved',s.movie_id is not null,'points',s.points,'finished',fin,'admin',is_admin(),'gave_up',exists(select 1 from giveups where movie_id=m.id and user_id=auth.uid()),
    'total',(select count(*) from movie_clues where movie_id=m.id),'clues',(select coalesce(jsonb_agg(jsonb_build_object('kind',c.kind,'content',c.content) order by c.position),'[]') from movie_clues c where c.movie_id=m.id and (fin or c.position<=n+1)),
    'attempts',(select coalesce(jsonb_agg(jsonb_build_object('guess',a.guess,'ok',a.is_correct,'skipped',a.skipped) order by a.id),'[]') from attempts a where a.movie_id=m.id and a.user_id=auth.uid()),
    'title',case when fin then (select title from movie_answers where movie_id=m.id) end,
    'details',case when fin then (select to_jsonb(d) from movie_details d where d.movie_id=m.id) end);
end $$;

-- Verifica server-side del tentativo e assegnazione punti (100, -20 per ogni errore, minimo 20)
create function submit_guess(p_movie_id bigint, p_guess text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare m movies; n int; ok boolean; pts int:=0; a movie_answers; g text;
begin
  select * into m from movies where id=p_movie_id and status='active';
  if not found then raise exception 'Quiz non attivo'; end if;
  if exists(select 1 from solves where movie_id=m.id and user_id=auth.uid()) then raise exception 'Hai già indovinato'; end if;
  if exists(select 1 from giveups where movie_id=m.id and user_id=auth.uid()) then raise exception 'Ti sei arreso su questo quiz'; end if;
  select count(*) into n from attempts where movie_id=m.id and user_id=auth.uid();
  if n>=m.max_attempts then raise exception 'Tentativi esauriti'; end if;
  select * into a from movie_answers where movie_id=m.id;
  g := norm(p_guess);
  ok := g<>'' and (g=norm(a.title) or exists(select 1 from unnest(a.aliases) x where norm(x)=g));
  insert into attempts(movie_id,user_id,guess,is_correct) values(m.id,auth.uid(),left(p_guess,200),ok);
  if ok then pts:=greatest(100-20*n,20); insert into solves(movie_id,user_id,attempts_used,points) values(m.id,auth.uid(),n+1,pts); end if;
  return jsonb_build_object('correct',ok,'points',pts);
end $$;

create view leaderboard with (security_invoker=true) as
  select p.id, p.name, sum(s.points)::int as points, count(*)::int as films
  from solves s join profiles p on p.id=s.user_id group by p.id, p.name;

-- Permessi per la Data API (dal 2026 le nuove tabelle non sono esposte in automatico).
-- Qui decidono SOLO l'accesso alle tabelle; le righe visibili le decidono le policy RLS sopra.
grant usage on schema public to anon, authenticated;
grant select on profiles, movies, attempts, solves, leaderboard to authenticated;
grant insert, update, delete on profiles, movies, movie_answers, movie_clues, movie_details to authenticated; -- consentito solo agli admin dalle policy
grant select on movie_answers, movie_clues, movie_details to authenticated;                                   -- le policy lo limitano agli admin
grant usage, select on all sequences in schema public to authenticated;
grant execute on function is_admin() to authenticated;
grant execute on function get_puzzle(bigint) to authenticated;
grant execute on function submit_guess(bigint, text) to authenticated;

-- ===== Integrazione TMDB (chiamate dal database con l'estensione http) =====
-- Funzione interna: chiama TMDB con il token salvato in app_settings (mai esposto al client)
create or replace function tmdb_get(p_path text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare tok text; r extensions.http_response;
begin
  select value into tok from app_settings where key='tmdb_token';
  if tok is null or tok like 'INSERISCI%' then raise exception 'Token TMDB non configurato'; end if;
  perform set_config('http.curlopt_timeout_msec','8000',true);
  r := extensions.http(('GET','https://api.themoviedb.org/3'||p_path,
        array[extensions.http_header('Authorization','Bearer '||tok),extensions.http_header('Accept','application/json')],null,null)::extensions.http_request);
  if r.status<>200 then raise exception 'TMDB ha risposto con errore %', r.status; end if;
  return r.content::jsonb;
end $$;

-- Nomi in alfabeto occidentale: se un nome è in caratteri non latini (cinese, giapponese, coreano...),
-- cerca su TMDB una variante romanizzata tra i "nomi alternativi" della persona; se non c'è, lascia l'originale.
create or replace function tmdb_latin(p_id int, p_name text) returns text language plpgsql security definer set search_path=public,extensions as $$
declare p jsonb; alt text;
begin
  if p_name is null or p_name !~ '[^\u0020-\u024F\u1E00-\u1EFF\u2010-\u2015\u2018\u2019]' then return p_name; end if;
  begin
    p := tmdb_get('/person/'||p_id);
  exception when others then
    return p_name;
  end;
  select t.a into alt from jsonb_array_elements_text(coalesce(p->'also_known_as','[]'::jsonb)) as t(a)
   where t.a !~ '[^\u0020-\u024F\u1E00-\u1EFF\u2010-\u2015\u2018\u2019]' and btrim(t.a)<>''
   order by (t.a ~ ' ') desc, length(t.a) limit 1;
  return coalesce(alt, p_name);
end $$;

-- Funzione interna: scheda normalizzata (titolo, titoli alternativi, anno, regia, cast, trama, locandina...)
create or replace function tmdb_movie(p_id int) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare d jsonb; al text[]; dir text; cast_l text;
begin
  d := tmdb_get('/movie/'||p_id||'?language=it-IT&append_to_response=credits,alternative_titles,translations');
  select array_agg(distinct s.t) into al from (
    select d->>'title' as t
    union all select d->>'original_title'
    union all select x.v->>'title' from jsonb_array_elements(coalesce(d->'alternative_titles'->'titles','[]'::jsonb)) as x(v) where x.v->>'iso_3166_1' in ('IT','US','GB')
    union all select y.v->'data'->>'title' from jsonb_array_elements(coalesce(d->'translations'->'translations','[]'::jsonb)) as y(v) where y.v->>'iso_639_1' in ('it','en')
  ) s where s.t is not null and btrim(s.t)<>'';
  select string_agg(tmdb_latin((c.v->>'id')::int, c.v->>'name'), ', ') into dir from jsonb_array_elements(coalesce(d->'credits'->'crew','[]'::jsonb)) as c(v) where c.v->>'job'='Director';
  select string_agg(tmdb_latin(q.id, q.n), ', ' order by q.o) into cast_l from (
    select (c.v->>'id')::int as id, c.v->>'name' as n, (c.v->>'order')::int as o from jsonb_array_elements(coalesce(d->'credits'->'cast','[]'::jsonb)) as c(v) order by o limit 8) q;
  return jsonb_build_object(
    'tmdb_id', p_id,
    'title', coalesce(nullif(d->>'title',''), d->>'original_title'),
    'aliases', to_jsonb(coalesce(al[1:40], '{}'::text[])),
    'year', nullif(left(coalesce(d->>'release_date',''),4),'')::int,
    'runtime', nullif(d->>'runtime','')::int,
    'genres', (select string_agg(g.v->>'name', ', ') from jsonb_array_elements(coalesce(d->'genres','[]'::jsonb)) as g(v)),
    'director', dir, 'cast', cast_l,
    'plot', nullif(d->>'overview',''),
    'poster_url', case when d->>'poster_path' is not null then 'https://image.tmdb.org/t/p/w500'||(d->>'poster_path') end);
end $$;

-- Ricerca film (solo admin)
create or replace function tmdb_search(p_query text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare d jsonb;
begin
  if not is_admin() then raise exception 'Solo admin'; end if;
  d := tmdb_get('/search/movie?language=it-IT&include_adult=false&query='||extensions.urlencode(p_query::varchar));
  return coalesce((select jsonb_agg(jsonb_build_object('id',(r.v->>'id')::int,'title',r.v->>'title','original_title',r.v->>'original_title',
      'year',nullif(left(coalesce(r.v->>'release_date',''),4),''),
      'poster',case when r.v->>'poster_path' is not null then 'https://image.tmdb.org/t/p/w185'||(r.v->>'poster_path') end))
    from (select e.v from jsonb_array_elements(coalesce(d->'results','[]'::jsonb)) as e(v) limit 8) r), '[]'::jsonb);
end $$;

-- Anteprima scheda (solo admin)
create or replace function tmdb_preview(p_id int) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
begin
  if not is_admin() then raise exception 'Solo admin'; end if;
  return tmdb_movie(p_id);
end $$;

-- Crea il quiz: titolo, alias e scheda arrivano da TMDB; gli indizi li scrive l'admin (solo admin)
create or replace function create_movie(p_tmdb_id int, p_clues text[], p_max int default 10, p_notes text default null) returns bigint
language plpgsql security definer set search_path=public,extensions as $$
declare d jsonb; mid bigint;
begin
  if not is_admin() then raise exception 'Solo admin'; end if;
  if not exists(select 1 from unnest(p_clues) c where btrim(c)<>'') then raise exception 'Serve almeno un indizio'; end if;
  if exists(select 1 from movies where tmdb_id=p_tmdb_id) then raise exception 'Questo film è già presente'; end if;
  d := tmdb_movie(p_tmdb_id);
  insert into movies(tmdb_id,max_attempts) values(p_tmdb_id, greatest(1,least(coalesce(p_max,10),10))) returning id into mid;
  insert into movie_answers(movie_id,title,aliases) values(mid, d->>'title', array(select jsonb_array_elements_text(d->'aliases')));
  insert into movie_clues(movie_id,position,content)
    select mid, (row_number() over (order by t.ord))::int, btrim(t.c) from unnest(p_clues) with ordinality as t(c,ord) where btrim(t.c)<>'';
  insert into movie_details(movie_id,year,director,cast_list,plot,poster_url,genres,runtime,notes)
    values(mid,(d->>'year')::int,d->>'director',d->>'cast',d->>'plot',d->>'poster_url',d->>'genres',(d->>'runtime')::int,nullif(btrim(coalesce(p_notes,'')),''));
  return mid;
end $$;

revoke all on function tmdb_get(text), tmdb_movie(int), tmdb_latin(int,text) from public, anon, authenticated;
grant execute on function tmdb_search(text), tmdb_preview(int), create_movie(int,text[],int,text) to authenticated;

-- Funzione per il ping periodico (tiene sveglio il progetto gratuito)
create function ping() returns text language sql security definer set search_path=public as
$$ select case when count(*) >= 0 then 'ok' end from profiles $$;
grant execute on function ping() to anon;

-- AGGIORNAMENTO v2: numerazione, programmazione, suggerimenti TMDB, strumenti admin
alter table movies add column if not exists num int;
alter table movies add column if not exists publish_at timestamptz;
update movies m set num = s.n from (select id, row_number() over (order by id) n from movies) s where m.id = s.id and m.num is null;
alter table movies drop constraint if exists movies_status_check;
alter table movies add constraint movies_status_check check (status in ('draft','scheduled','active','closed'));
drop policy if exists m_read on movies;
create policy m_read on movies for select to authenticated using (status in ('active','closed') or is_admin());

create or replace function set_movie_num() returns trigger language plpgsql as $$
begin if new.num is null then select coalesce(max(num),0)+1 into new.num from movies; end if; return new; end $$;
drop trigger if exists movie_num on movies;
create trigger movie_num before insert on movies for each row execute function set_movie_num();

-- Attiva i quiz programmati arrivati all'orario (chiamata dal sito)
create or replace function activate_due() returns void language sql security definer set search_path=public as
$$ update movies set status='active' where status='scheduled' and publish_at<=now() $$;

create or replace function get_puzzle(p_movie_id bigint) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare m movies; n int; s solves; fin boolean;
begin
  select * into m from movies where id=p_movie_id and (status in ('active','closed') or is_admin());
  if not found then raise exception 'Quiz non trovato'; end if;
  select count(*) into n from attempts where movie_id=m.id and user_id=auth.uid() and not is_correct;
  select * into s from solves where movie_id=m.id and user_id=auth.uid();
  fin := s.movie_id is not null or n>=m.max_attempts or m.status='closed' or exists(select 1 from giveups where movie_id=m.id and user_id=auth.uid()) or is_admin();
  return jsonb_build_object('id',m.id,'num',m.num,'created',m.created_at,'status',m.status,'max_attempts',m.max_attempts,
    'solved',s.movie_id is not null,'points',s.points,'finished',fin,'admin',is_admin(),'gave_up',exists(select 1 from giveups where movie_id=m.id and user_id=auth.uid()),
    'total',(select count(*) from movie_clues where movie_id=m.id),'clues',(select coalesce(jsonb_agg(jsonb_build_object('kind',c.kind,'content',c.content) order by c.position),'[]') from movie_clues c where c.movie_id=m.id and (fin or c.position<=n+1)),
    'attempts',(select coalesce(jsonb_agg(jsonb_build_object('guess',a.guess,'ok',a.is_correct,'skipped',a.skipped) order by a.id),'[]') from attempts a where a.movie_id=m.id and a.user_id=auth.uid()),
    'title',case when fin then (select title from movie_answers where movie_id=m.id) end,
    'details',case when fin then (select to_jsonb(d) from movie_details d where d.movie_id=m.id) end);
end $$;

drop function if exists submit_guess(bigint, text);
create or replace function submit_guess(p_movie_id bigint, p_guess text, p_tmdb_id int default null) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare m movies; n int; ok boolean; pts int:=0; a movie_answers; g text;
begin
  select * into m from movies where id=p_movie_id and status='active';
  if not found then raise exception 'Quiz non attivo'; end if;
  if exists(select 1 from solves where movie_id=m.id and user_id=auth.uid()) then raise exception 'Hai già indovinato'; end if;
  if exists(select 1 from giveups where movie_id=m.id and user_id=auth.uid()) then raise exception 'Ti sei arreso su questo quiz'; end if;
  select count(*) into n from attempts where movie_id=m.id and user_id=auth.uid();
  if n>=m.max_attempts then raise exception 'Tentativi esauriti'; end if;
  select * into a from movie_answers where movie_id=m.id;
  g := norm(p_guess);
  ok := (p_tmdb_id is not null and p_tmdb_id=m.tmdb_id) or (g<>'' and (g=norm(a.title) or exists(select 1 from unnest(a.aliases) x where norm(x)=g)));
  insert into attempts(movie_id,user_id,guess,is_correct) values(m.id,auth.uid(),left(p_guess,200),ok);
  if ok then pts:=greatest(100-20*n,20); insert into solves(movie_id,user_id,attempts_used,points) values(m.id,auth.uid(),n+1,pts); end if;
  return jsonb_build_object('correct',ok,'points',pts);
end $$;

-- Suggerimenti per i player mentre scrivono la risposta
create or replace function tmdb_suggest(p_query text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare d jsonb;
begin
  if auth.uid() is null or length(btrim(p_query))<3 then return '[]'::jsonb; end if;
  d := tmdb_get('/search/movie?language=it-IT&include_adult=false&query='||extensions.urlencode(p_query::varchar));
  return coalesce((select jsonb_agg(jsonb_build_object('id',(r.v->>'id')::int,'title',r.v->>'title','original_title',r.v->>'original_title',
      'poster',case when r.v->>'poster_path' is not null then 'https://image.tmdb.org/t/p/w185'||(r.v->>'poster_path') end))
    from (select e.v from jsonb_array_elements(coalesce(d->'results','[]'::jsonb)) as e(v) limit 6) r), '[]'::jsonb);
end $$;

-- Strumenti admin sui tentativi
create or replace function admin_reset(p_movie_id bigint, p_user_id uuid) returns void language plpgsql security definer set search_path=public as $$
begin
  if not is_admin() then raise exception 'Solo admin'; end if;
  delete from solves where movie_id=p_movie_id and user_id=p_user_id;
  delete from giveups where movie_id=p_movie_id and user_id=p_user_id;
  delete from attempts where movie_id=p_movie_id and user_id=p_user_id;
end $$;
create or replace function admin_accept(p_attempt_id bigint) returns void language plpgsql security definer set search_path=public as $$
declare a attempts; n int;
begin
  if not is_admin() then raise exception 'Solo admin'; end if;
  select * into a from attempts where id=p_attempt_id;
  if not found then raise exception 'Tentativo non trovato'; end if;
  if a.skipped then raise exception 'Un indizio saltato non può essere accettato'; end if;
  select count(*) into n from attempts where movie_id=a.movie_id and user_id=a.user_id and id<a.id;
  update attempts set is_correct=true where id=a.id;
  insert into solves(movie_id,user_id,attempts_used,points) values(a.movie_id,a.user_id,n+1,greatest(100-20*n,20)) on conflict do nothing;
end $$;

grant execute on function activate_due() to authenticated;
grant execute on function get_puzzle(bigint) to authenticated;
grant execute on function submit_guess(bigint, text, int) to authenticated;
grant execute on function tmdb_suggest(text) to authenticated;
grant execute on function admin_reset(bigint, uuid) to authenticated;
grant execute on function admin_accept(bigint) to authenticated;

-- Aggiornamenti in diretta della classifica
do $$ begin alter publication supabase_realtime add table solves; exception when others then null; end $$;

-- AGGIORNAMENTO v5: pulsante "Mi arrendo" (ora sempre disponibile, vedi v8)
create table if not exists giveups(
  movie_id bigint references movies on delete cascade,
  user_id uuid references profiles on delete cascade,
  created_at timestamptz default now(),
  primary key (movie_id, user_id));
alter table giveups enable row level security;
drop policy if exists g_read on giveups;
create policy g_read on giveups for select to authenticated using (user_id=auth.uid() or is_admin());
grant select on giveups to authenticated;

create or replace function give_up(p_movie_id bigint) returns void language plpgsql security definer set search_path=public as $$
declare m movies;
begin
  select * into m from movies where id=p_movie_id and status='active';
  if not found then raise exception 'Quiz non attivo'; end if;
  if exists(select 1 from solves where movie_id=m.id and user_id=auth.uid()) then raise exception 'Hai già indovinato'; end if;
  insert into giveups(movie_id,user_id) values(m.id,auth.uid()) on conflict do nothing;
end $$;
grant execute on function give_up(bigint) to authenticated;

-- AGGIORNAMENTO v6: elenco dell'archivio con le locandine (visibili solo quando il film è risolto, chiuso o concluso)
create or replace function archive_list() returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id',m.id,'num',m.num,'status',m.status,
    'poster', case when is_admin() or m.status='closed'
        or exists(select 1 from solves s where s.movie_id=m.id and s.user_id=auth.uid())
        or exists(select 1 from giveups g where g.movie_id=m.id and g.user_id=auth.uid())
        or (select count(*) from attempts a where a.movie_id=m.id and a.user_id=auth.uid() and not a.is_correct)>=m.max_attempts
      then (select d.poster_url from movie_details d where d.movie_id=m.id) end) order by m.num desc)
    from movies m where m.status in ('active','closed')), '[]'::jsonb);
end $$;
grant execute on function archive_list() to authenticated;

-- AGGIORNAMENTO v7: indizi con fotogrammi del film (da TMDB o link manuale)
alter table movie_clues add column if not exists kind text not null default 'text';
alter table movie_clues drop constraint if exists movie_clues_kind_check;
alter table movie_clues add constraint movie_clues_kind_check check (kind in ('text','image'));

-- Fotogrammi candidati da TMDB (immagini senza testo, ordinate per voto) - solo admin
create or replace function tmdb_frames(p_id int) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare d jsonb;
begin
  if not is_admin() then raise exception 'Solo admin'; end if;
  d := tmdb_get('/movie/'||p_id||'/images?include_image_language=null');
  return coalesce((select jsonb_agg(jsonb_build_object('url','https://image.tmdb.org/t/p/w780'||(x.v->>'file_path'),'thumb','https://image.tmdb.org/t/p/w300'||(x.v->>'file_path')) order by (x.v->>'vote_average')::numeric desc nulls last)
    from (select e.v from jsonb_array_elements(coalesce(d->'backdrops','[]'::jsonb)) as e(v) where (e.v->>'width')::int >= 1000 order by (e.v->>'vote_average')::numeric desc nulls last limit 30) x), '[]'::jsonb);
end $$;
grant execute on function tmdb_frames(int) to authenticated;

-- AGGIORNAMENTO v9: elenco utenti per l'admin (dati di registrazione da auth.users, visibili solo all'admin)
create or replace function admin_users() returns jsonb language plpgsql security definer set search_path=public,auth as $$
begin
  if not is_admin() then raise exception 'Solo admin'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id',p.id,'name',p.name,'role',p.role,'created_at',u.created_at,'last_sign_in',u.last_sign_in_at,
      'points',coalesce((select sum(s.points) from public.solves s where s.user_id=p.id),0),
      'solved',(select count(*) from public.solves s where s.user_id=p.id),
      'attempts',(select count(*) from public.attempts a where a.user_id=p.id)) order by u.created_at desc)
    from public.profiles p join auth.users u on u.id=p.id), '[]'::jsonb);
end $$;
grant execute on function admin_users() to authenticated;

-- AGGIORNAMENTO v11: l'admin può promuovere/declassare e eliminare utenti
create or replace function admin_set_role(p_user uuid, p_role text) returns void language plpgsql security definer set search_path=public as $$
begin
  if not is_admin() then raise exception 'Solo admin'; end if;
  if p_role not in ('admin','player') then raise exception 'Ruolo non valido'; end if;
  if p_user = auth.uid() then raise exception 'Non puoi cambiare il tuo ruolo'; end if;
  update profiles set role=p_role where id=p_user;
  if not found then raise exception 'Utente non trovato'; end if;
end $$;

create or replace function admin_delete_user(p_user uuid) returns void language plpgsql security definer set search_path=public,auth as $$
begin
  if not is_admin() then raise exception 'Solo admin'; end if;
  if p_user = auth.uid() then raise exception 'Non puoi eliminare te stesso'; end if;
  if exists(select 1 from public.profiles where id=p_user and role='admin') then raise exception 'Declassa prima questo utente a player'; end if;
  delete from public.attempts where user_id=p_user;
  delete from auth.users where id=p_user;
end $$;
grant execute on function admin_set_role(uuid, text), admin_delete_user(uuid) to authenticated;

-- AGGIORNAMENTO v12: pulsante "Salta indizio" (conta come un tentativo)
alter table attempts add column if not exists skipped boolean not null default false;

create or replace function skip_clue(p_movie_id bigint) returns void language plpgsql security definer set search_path=public as $$
declare m movies; n int; tot int;
begin
  select * into m from movies where id=p_movie_id and status='active';
  if not found then raise exception 'Quiz non attivo'; end if;
  if exists(select 1 from solves where movie_id=m.id and user_id=auth.uid()) then raise exception 'Hai già indovinato'; end if;
  if exists(select 1 from giveups where movie_id=m.id and user_id=auth.uid()) then raise exception 'Ti sei arreso su questo quiz'; end if;
  select count(*) into n from attempts where movie_id=m.id and user_id=auth.uid();
  select count(*) into tot from movie_clues where movie_id=m.id;
  if n + 1 >= m.max_attempts then raise exception 'Ultimo tentativo: non puoi saltare'; end if;
  if n + 1 >= tot then raise exception 'Non ci sono altri indizi da sbloccare'; end if;
  insert into attempts(movie_id,user_id,guess,is_correct,skipped) values(m.id,auth.uid(),'Saltato',false,true);
end $$;
grant execute on function skip_clue(bigint) to authenticated;

-- AGGIORNAMENTO v13: accesso con nome utente e codice di invito (nessuna email).
-- Supabase Auth richiede comunque un identificativo interno: lo ricaviamo dal nome (nome@paxdle.invalid).
-- Non è un indirizzo reale, non riceve posta e l'app non lo mostra né lo usa per riconoscere le persone (l'ID è l'UUID).
create or replace function login_key(p_name text) returns text language sql stable security definer set search_path=public,extensions as
$$ select norm(p_name) || '@paxdle.invalid' $$;

create or replace function register(p_name text, p_password text, p_code text) returns void language plpgsql security definer set search_path=public,extensions,auth as $$
declare v_name text := btrim(coalesce(p_name,'')); v_key text; v_id uuid := gen_random_uuid();
begin
  if length(v_name) < 3 or length(v_name) > 24 then raise exception 'Il nome utente deve avere da 3 a 24 caratteri'; end if;
  if length(norm(v_name)) < 3 then raise exception 'Il nome utente deve contenere almeno 3 lettere o numeri'; end if;
  if length(coalesce(p_password,'')) < 6 then raise exception 'La password deve avere almeno 6 caratteri'; end if;
  if lower(btrim(coalesce(p_code,''))) <> lower((select value from public.app_settings where key='invite_code')) then raise exception 'Codice di invito non valido'; end if;
  v_key := norm(v_name) || '@paxdle.invalid';
  if exists(select 1 from auth.users where email = v_key) then raise exception 'Nome utente già in uso'; end if;
  insert into auth.users (instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at,
      confirmation_token,recovery_token,email_change_token_new,email_change,email_change_token_current,phone_change,phone_change_token,reauthentication_token)
  values ('00000000-0000-0000-0000-000000000000',v_id,'authenticated','authenticated',v_key,crypt(p_password,gen_salt('bf')),now(),
      '{"provider":"email","providers":["email"]}'::jsonb,jsonb_build_object('name',v_name,'invite_code',btrim(p_code)),now(),now(),'','','','','','','','');
  insert into auth.identities (id,user_id,provider_id,identity_data,provider,last_sign_in_at,created_at,updated_at)
  values (gen_random_uuid(),v_id,v_id::text,jsonb_build_object('sub',v_id::text,'email',v_key,'email_verified',true),'email',now(),now(),now());
end $$;

-- L'admin può reimpostare la password di un utente (non esiste il recupero via email)
create or replace function admin_set_password(p_user uuid, p_password text) returns void language plpgsql security definer set search_path=public,extensions,auth as $$
begin
  if not is_admin() then raise exception 'Solo admin'; end if;
  if length(coalesce(p_password,'')) < 6 then raise exception 'La password deve avere almeno 6 caratteri'; end if;
  update auth.users set encrypted_password = crypt(p_password, gen_salt('bf')), updated_at = now() where id = p_user;
  if not found then raise exception 'Utente non trovato'; end if;
end $$;

grant execute on function login_key(text), register(text, text, text) to anon, authenticated;
grant execute on function admin_set_password(uuid, text) to authenticated;

-- Elenco utenti senza email e suggerimenti senza anno
create or replace function admin_users() returns jsonb language plpgsql security definer set search_path=public,auth as $$
begin
  if not is_admin() then raise exception 'Solo admin'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id',p.id,'name',p.name,'role',p.role,'created_at',u.created_at,'last_sign_in',u.last_sign_in_at,
      'points',coalesce((select sum(s.points) from public.solves s where s.user_id=p.id),0),
      'solved',(select count(*) from public.solves s where s.user_id=p.id),
      'attempts',(select count(*) from public.attempts a where a.user_id=p.id)) order by u.created_at desc)
    from public.profiles p join auth.users u on u.id=p.id), '[]'::jsonb);
end $$;
create or replace function tmdb_suggest(p_query text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare d jsonb;
begin
  if auth.uid() is null or length(btrim(p_query))<3 then return '[]'::jsonb; end if;
  d := tmdb_get('/search/movie?language=it-IT&include_adult=false&query='||extensions.urlencode(p_query::varchar));
  return coalesce((select jsonb_agg(jsonb_build_object('id',(r.v->>'id')::int,'title',r.v->>'title','original_title',r.v->>'original_title',
      'poster',case when r.v->>'poster_path' is not null then 'https://image.tmdb.org/t/p/w185'||(r.v->>'poster_path') end))
    from (select e.v from jsonb_array_elements(coalesce(d->'results','[]'::jsonb)) as e(v) limit 6) r), '[]'::jsonb);
end $$;

-- AGGIORNAMENTO v14: avatar dei giocatori (mostrato in classifica) e scheda profilo
alter table profiles add column if not exists avatar text;

create or replace function set_avatar(p_avatar text) returns void language plpgsql security definer set search_path=public as $$
begin
  if auth.uid() is null then raise exception 'Accesso richiesto'; end if;
  if p_avatar is not null and p_avatar !~ '^[a-z0-9_-]{1,20}$' then raise exception 'Avatar non valido'; end if;
  update profiles set avatar = p_avatar where id = auth.uid();
end $$;
grant execute on function set_avatar(text) to authenticated;

create or replace view leaderboard with (security_invoker=true) as
  select p.id, p.name, sum(s.points)::int as points, count(*)::int as films, p.avatar
  from solves s join profiles p on p.id=s.user_id group by p.id, p.name, p.avatar;

-- Dopo la tua registrazione, rendi te stesso admin:
-- update profiles set role='admin' where norm(name)=norm('IlTuoNomeUtente');
-- Per cambiare il codice in seguito:
-- update app_settings set value='nuovo-codice' where key='invite_code';
