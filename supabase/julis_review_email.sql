-- Juli's Studios: email Juli when a new review is waiting for approval.
-- julis_submit_review now returns {"id": ..., "token": ...}; the token can be
-- traded once for the review details via julis_review_for_email. Safe to re-run.
alter table public.julis_reviews add column if not exists email_token text;

drop function if exists public.julis_submit_review(integer, text, integer, text);
create function public.julis_submit_review(
  p_product_id integer, p_name text, p_rating integer, p_message text)
returns jsonb
language plpgsql volatile security definer set search_path = public, extensions
as $$
declare
  k text := coalesce(nullif(trim(split_part(
    coalesce(nullif(current_setting('request.headers', true), '')::json->>'x-forwarded-for', ''),
    ',', 1)), ''), 'unknown');
  n text := trim(coalesce(p_name, ''));
  m text := trim(coalesce(p_message, ''));
  new_id bigint;
  tok text := encode(extensions.gen_random_bytes(18), 'hex');
begin
  if not exists (select 1 from public.julis_products where id = p_product_id) then
    raise exception 'product not found';
  end if;
  if p_rating is null or p_rating < 1 or p_rating > 5 then
    raise exception 'rating must be 1-5';
  end if;
  if char_length(n) < 1 or char_length(n) > 40 then
    raise exception 'name must be 1-40 characters';
  end if;
  if char_length(m) < 1 or char_length(m) > 500 then
    raise exception 'message must be 1-500 characters';
  end if;
  perform pg_advisory_xact_lock(hashtext('julis_review:' || k));
  if (select count(*) from public.julis_review_attempts
       where client = k and at > now() - interval '1 hour') >= 5 then
    raise exception 'too many reviews, try again later' using errcode = 'P0001';
  end if;
  insert into public.julis_review_attempts (client) values (k);
  delete from public.julis_review_attempts where at < now() - interval '1 day';
  insert into public.julis_reviews (product_id, name, rating, message, approved, email_token)
  values (p_product_id, n, p_rating, m, false, tok)
  returning id into new_id;
  return jsonb_build_object('id', new_id, 'token', tok);
end;
$$;

-- Returns the review once (the token is cleared), or null.
create or replace function public.julis_review_for_email(p_id bigint, p_token text)
returns jsonb
language plpgsql volatile security definer set search_path = public
as $$
declare
  r public.julis_reviews;
begin
  update public.julis_reviews
     set email_token = null
   where id = p_id and email_token is not null and email_token = p_token
  returning * into r;
  if r.id is null then
    return null;
  end if;
  return jsonb_build_object('id', r.id, 'created_at', r.created_at, 'name', r.name,
    'rating', r.rating, 'message', r.message,
    'product', (select p.name from public.julis_products p where p.id = r.product_id));
end;
$$;

revoke all on function public.julis_submit_review(integer, text, integer, text) from public;
revoke all on function public.julis_review_for_email(bigint, text) from public;
revoke all on function public.julis_review_for_email(bigint, text) from anon, authenticated;
grant execute on function public.julis_submit_review(integer, text, integer, text) to anon, authenticated;
grant execute on function public.julis_review_for_email(bigint, text) to service_role;
