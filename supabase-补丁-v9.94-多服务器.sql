-- ============================================================
-- HanBer 云坛 v9.94 · 多服务器（总坛 / 惠民特区）
-- 说明：只做「加字段 + 加索引」，不动已有数据；历史内容全部落到 main。
-- 执行环境：Supabase → SQL Editor（整段粘进去 Run 一次即可，可重复执行）
-- ============================================================

do $$
declare t text;
begin
  foreach t in array array[
    'profiles','posts','comments','messages','notifications','post_likes',
    'user_signins','user_settings','topics','signins','follows','circles',
    'announcements','user_blocks','spin_logs','skins','sensitive_words'
  ] loop
    execute format('alter table public.%I add column if not exists server text not null default %L', t, 'main');
  end loop;
end $$;

-- 常用索引：按服务器筛列表
create index if not exists posts_server_time_idx       on public.posts (server, last_reply_at desc);
create index if not exists comments_server_post_idx    on public.comments (server, post_id);
create index if not exists notifications_server_user_idx on public.notifications (server, user_id);
create index if not exists messages_server_time_idx    on public.messages (server, created_at desc);
create index if not exists circles_server_idx          on public.circles (server);
create index if not exists topics_server_idx           on public.topics (server);
create index if not exists profiles_server_idx         on public.profiles (server);

-- 视图：profiles_public 若存在，补上 server（视图列不能直接 add column，只能重建；
-- 这里用 CREATE OR REPLACE 把 server 带上，其他列保持视图原有定义若不确定可跳过本段）
-- 跳过：视图定义不属于本次改动范围，前端不会对视图加 server 条件。

-- 自检：跑完应该每个表都有 server 列，且全部是 'main'
select 'posts' as t, count(*) filter (where server='main') as main_rows, count(*) as all_rows from public.posts
union all select 'comments', count(*) filter (where server='main'), count(*) from public.comments
union all select 'circles',  count(*) filter (where server='main'), count(*) from public.circles
union all select 'profiles', count(*) filter (where server='main'), count(*) from public.profiles;
