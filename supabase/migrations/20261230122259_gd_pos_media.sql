-- Restrict mutations under the new cashier prefix only. Catalog images remain publicly readable.
do $$
begin
  if not (select relrowsecurity from pg_class where oid='storage.objects'::regclass) then
    raise exception 'Storage RLS is required';
  end if;
end $$;
create policy gd_cashier_media_insert on storage.objects as restrictive for insert to anon,authenticated
  with check (bucket_id <> 'product-media' or name not like 'pos-v1/%');
create policy gd_cashier_media_update on storage.objects as restrictive for update to anon,authenticated
  using (bucket_id <> 'product-media' or name not like 'pos-v1/%')
  with check (bucket_id <> 'product-media' or name not like 'pos-v1/%');
create policy gd_cashier_media_delete on storage.objects as restrictive for delete to anon,authenticated
  using (bucket_id <> 'product-media' or name not like 'pos-v1/%');
