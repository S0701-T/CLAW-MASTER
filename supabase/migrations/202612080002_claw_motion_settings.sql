create table if not exists public.claw_motion_settings (
 id boolean primary key default true check (id = true),
 settings jsonb not null default '{"minX":8,"maxX":92,"minY":8,"maxY":92,"initialX":50,"initialY":50,"step":0.8,"interval":30,"moveMs":55,"clawWidth":72,"cableLength":57,"prongOpen":25,"prongClosed":5,"dropMs":650}'::jsonb,
 updated_at timestamptz not null default now()
);
insert into public.claw_motion_settings (id) values (true) on conflict (id) do nothing;
alter table public.claw_motion_settings enable row level security;
revoke all on public.claw_motion_settings from anon, authenticated;
create or replace function public.get_claw_motion_settings()
returns jsonb language sql security definer set search_path=public
as $$ select settings from public.claw_motion_settings where id=true; $$;
create or replace function public.admin_set_claw_motion_settings(p_settings jsonb)
returns boolean language plpgsql security definer set search_path=public
as $$
begin
 if not public.is_claw_admin() then raise exception '管理者権限が必要です'; end if;
 if jsonb_typeof(p_settings) <> 'object' then raise exception '設定データが不正です'; end if;
 insert into public.claw_motion_settings(id,settings,updated_at) values(true,p_settings,now())
 on conflict(id) do update set settings=excluded.settings,updated_at=now();
 return true;
end;
$$;
revoke all on function public.get_claw_motion_settings() from public;
revoke all on function public.admin_set_claw_motion_settings(jsonb) from public, anon;
grant execute on function public.get_claw_motion_settings() to anon, authenticated;
grant execute on function public.admin_set_claw_motion_settings(jsonb) to authenticated;
