-- 005: remove swap functionality.
-- Run in Supabase after 004_ratings.sql.

drop trigger if exists trade_offers_guard on trade_offers;

alter table items drop column if exists open_to_trade;
alter table trade_offers drop column if exists offered_item_id;

create or replace function guard_trade_offer() returns trigger
language plpgsql set search_path = public as $$
declare
  me uuid := auth.uid();
  wanted items;
begin
  if current_user not in ('authenticated', 'anon') then return new; end if;

  if tg_op = 'INSERT' then
    if new.status <> 'pending' then
      raise exception 'A new offer has to start as pending.';
    end if;
    if new.cash_pence <= 0 then
      raise exception 'A buy offer must include a cash amount.';
    end if;
    select * into wanted from items where id = new.wanted_item_id;
    if wanted.id is null or wanted.status <> 'available' then
      raise exception 'This listing is no longer available.';
    end if;
    if wanted.owner_id = new.offerer_id then
      raise exception 'You can''t make an offer on your own listing.';
    end if;
    return new;
  end if;

  if (new.id, new.wanted_item_id, new.offerer_id, new.cash_pence,
      new.message, new.meetup_spot, new.meetup_when, new.created_at)
     is distinct from
     (old.id, old.wanted_item_id, old.offerer_id, old.cash_pence,
      old.message, old.meetup_spot, old.meetup_when, old.created_at) then
    raise exception 'An offer can''t be changed after it is sent. Withdraw it and send a new one.';
  end if;
  if new.status = old.status then return new; end if;
  if old.status <> 'pending' then
    raise exception 'This offer has already been answered.';
  end if;
  if me = old.offerer_id then
    if new.status <> 'withdrawn' then
      raise exception 'You can only withdraw your own offer.';
    end if;
  elsif new.status <> 'declined' then
    raise exception 'Offers can only be accepted with accept_offer().';
  end if;
  return new;
end $$;

create trigger trade_offers_guard
  before insert or update on trade_offers
  for each row execute function guard_trade_offer();

create or replace function accept_offer(offer_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  o trade_offers;
begin
  select * into o from trade_offers where id = offer_id and status = 'pending' for update;
  if o.id is null then raise exception 'Offer not found or already answered.'; end if;
  if not exists (select 1 from items where id = o.wanted_item_id and owner_id = auth.uid()) then
    raise exception 'Only the item owner can accept this offer.';
  end if;
  perform 1 from items where id = o.wanted_item_id for update;
  if exists (select 1 from items where id = o.wanted_item_id and status <> 'available') then
    raise exception 'This item is no longer available.';
  end if;
  update trade_offers set status = 'accepted' where id = offer_id;
  update trade_offers set status = 'declined'
    where id <> offer_id and status = 'pending' and wanted_item_id = o.wanted_item_id;
  update items set status = 'traded' where id = o.wanted_item_id;
end $$;
