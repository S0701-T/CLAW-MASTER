-- CLAW MASTER: persist each player's five visible prizes per machine.
-- Apply this migration in Supabase before publishing the matching frontend.

alter table public.profiles
  add column if not exists machine_slots jsonb not null default '{}'::jsonb;

create or replace function public.claw_prize_pool(p_custom jsonb)
returns jsonb
language sql
immutable
set search_path = ''
as $function$
  select '[
    {"id":"p1","name":"ピンクベア","emoji":"🧸","rarity":"N"},
    {"id":"p2","name":"ブルーうさぎ","emoji":"🐰","rarity":"N"},
    {"id":"p3","name":"ひよこ","emoji":"🐥","rarity":"N"},
    {"id":"p4","name":"ねこ","emoji":"🐱","rarity":"R"},
    {"id":"p5","name":"いぬ","emoji":"🐶","rarity":"R"},
    {"id":"p6","name":"パンダ","emoji":"🐼","rarity":"R"},
    {"id":"p7","name":"ドラゴン","emoji":"🐉","rarity":"SR"},
    {"id":"p8","name":"ユニコーン","emoji":"🦄","rarity":"SR"},
    {"id":"p9","name":"きらきらスター","emoji":"⭐","rarity":"SR"},
    {"id":"p10","name":"宇宙ねこ","emoji":"🐈","rarity":"SSR"},
    {"id":"p11","name":"レインボーくま","emoji":"🌈","rarity":"SSR"},
    {"id":"p12","name":"伝説のたまご","emoji":"🥚","rarity":"UR"},
    {"id":"p13","name":"スライム","emoji":"🟢","rarity":"N"},
    {"id":"p14","name":"メロンソーダ","emoji":"🍈","rarity":"R"},
    {"id":"p15","name":"流れ星","emoji":"🌠","rarity":"UR"}
  ]'::jsonb || coalesce(p_custom, '[]'::jsonb);
$function$;

create or replace function public.get_machine_slots(p_machine text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user uuid := auth.uid();
  v_profile public.profiles%rowtype;
  v_slots jsonb;
begin
  if v_user is null then raise exception 'ログインが必要です'; end if;
  if p_machine not in ('basic','candy','night') then raise exception 'マシン指定が不正です'; end if;

  select * into v_profile
  from public.profiles where id = v_user for update;
  if not found then raise exception 'プレイヤー情報がありません'; end if;

  v_slots := v_profile.machine_slots -> p_machine;
  if jsonb_typeof(v_slots) is distinct from 'array' then
    v_slots := null;
  elsif jsonb_array_length(v_slots) <> 5 then
    v_slots := null;
  end if;

  if v_slots is null then
    select jsonb_agg(value order by value->>'id')
    into v_slots
    from (
      select value
      from jsonb_array_elements(public.claw_prize_pool(v_profile.custom_prizes))
      order by random()
      limit 5
    ) chosen;

    update public.profiles
    set machine_slots = jsonb_set(coalesce(machine_slots, '{}'::jsonb), array[p_machine], v_slots, true)
    where id = v_user;
  end if;

  return v_slots;
end;
$function$;

-- Replace the old random-prize RPC with one that accepts the selected zero-based slot.
drop function if exists public.play_game(text);

create or replace function public.play_game(p_machine text, p_slot integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user uuid := auth.uid();
  v_profile public.profiles%rowtype;
  v_cost integer;
  v_rate numeric;
  v_success boolean;
  v_slots jsonb;
  v_prize jsonb;
  v_replacement jsonb;
  v_reward integer := 0;
begin
  if v_user is null then raise exception 'ログインが必要です'; end if;
  if p_machine not in ('basic','candy','night') then raise exception 'マシン指定が不正です'; end if;
  if p_slot is null or p_slot < 0 or p_slot > 4 then raise exception '景品位置が不正です'; end if;

  v_cost := case p_machine when 'basic' then 5 when 'candy' then 10 else 20 end;

  select * into v_profile
  from public.profiles where id = v_user for update;
  if not found then raise exception 'プレイヤー情報がありません'; end if;
  if v_profile.coins < v_cost then raise exception 'コインが足りません'; end if;

  v_slots := v_profile.machine_slots -> p_machine;
  if jsonb_typeof(v_slots) is distinct from 'array' then
    v_slots := null;
  elsif jsonb_array_length(v_slots) <> 5 then
    v_slots := null;
  end if;

  if v_slots is null then
    select jsonb_agg(value order by value->>'id')
    into v_slots
    from (
      select value
      from jsonb_array_elements(public.claw_prize_pool(v_profile.custom_prizes))
      order by random()
      limit 5
    ) chosen;
  end if;

  v_prize := v_slots -> p_slot;
  v_rate := case p_machine when 'basic' then 0.48 when 'candy' then 0.58 else 0.68 end;
  v_success := random() < v_rate;

  if v_success then
    select value into v_replacement
    from jsonb_array_elements(public.claw_prize_pool(v_profile.custom_prizes))
    order by random()
    limit 1;

    v_reward := round(
      (case v_prize ->> 'rarity'
        when 'N' then 3 when 'R' then 6 when 'SR' then 12
        when 'SSR' then 25 when 'UR' then 60 else 3 end)
      * (case p_machine when 'basic' then 1 when 'candy' then 1.4 else 2 end)
    );

    v_slots := jsonb_set(v_slots, array[p_slot::text], v_replacement, false);

    update public.profiles
    set
      coins = coins - v_cost + v_reward,
      plays = plays + 1,
      wins = wins + 1,
      collection = collection || jsonb_build_array(
        v_prize || jsonb_build_object('gotAt', extract(epoch from now()) * 1000)
      ),
      machine_slots = jsonb_set(coalesce(machine_slots, '{}'::jsonb), array[p_machine], v_slots, true)
    where id = v_user;
  else
    update public.profiles
    set
      coins = coins - v_cost,
      plays = plays + 1,
      machine_slots = jsonb_set(coalesce(machine_slots, '{}'::jsonb), array[p_machine], v_slots, true)
    where id = v_user;
  end if;

  select * into v_profile from public.profiles where id = v_user;

  return jsonb_build_object(
    'success', v_success,
    'prize', case when v_success then v_prize else null end,
    'slots', v_slots,
    'reward', v_reward,
    'coins', v_profile.coins,
    'gems', v_profile.gems,
    'plays', v_profile.plays,
    'wins', v_profile.wins,
    'collection', v_profile.collection
  );
end;
$function$;

revoke all on function public.claw_prize_pool(jsonb) from public, anon, authenticated;
revoke all on function public.get_machine_slots(text) from public, anon;
revoke all on function public.play_game(text, integer) from public, anon;
grant execute on function public.get_machine_slots(text) to authenticated;
grant execute on function public.play_game(text, integer) to authenticated;
