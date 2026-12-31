alter policy mm_market_images_public_read on storage.objects
to authenticated
using (
  bucket_id = 'mm-market-images'
  and (
    (storage.foldername(name))[1] = auth.uid()::text
    or auth.uid() = 'c15a56c6-844f-4a3d-a667-7b13283a5856'::uuid
  )
);
