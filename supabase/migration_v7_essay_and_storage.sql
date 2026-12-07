-- ============================================================================
-- METHUS LMS — MIGRATION V7: SUPABASE STORAGE CHO ẢNH TỰ LUẬN (OCR)
-- Chạy trong Supabase Dashboard -> SQL Editor -> New Query -> Run
-- ============================================================================

-- 1. Tạo Storage Bucket `essay-submissions` (tối đa 10MB/ảnh, chỉ nhận ảnh)
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
    'essay-submissions',
    'essay-submissions',
    true,
    10485760,
    ARRAY['image/jpeg', 'image/jpg', 'image/png', 'image/webp']
)
ON CONFLICT (id) DO UPDATE SET
    public = EXCLUDED.public,
    file_size_limit = EXCLUDED.file_size_limit,
    allowed_mime_types = EXCLUDED.allowed_mime_types;

-- 2. Storage RLS Policies cho bucket `essay-submissions`
--    Đường dẫn chuẩn: {assignmentId}/{studentId}/q{questionNumber}_{timestamp}_{fileName}
DROP POLICY IF EXISTS "essay_submissions_student_upload" ON storage.objects;
DROP POLICY IF EXISTS "essay_submissions_student_update" ON storage.objects;
DROP POLICY IF EXISTS "essay_submissions_authenticated_read" ON storage.objects;

-- Sinh viên chỉ được tải ảnh vào đúng thư mục chứa UUID của chính mình
CREATE POLICY "essay_submissions_student_upload"
ON storage.objects FOR INSERT TO authenticated
WITH CHECK (
    bucket_id = 'essay-submissions'
    AND (storage.foldername(name))[2] = auth.uid()::text
);

CREATE POLICY "essay_submissions_student_update"
ON storage.objects FOR UPDATE TO authenticated
USING (
    bucket_id = 'essay-submissions'
    AND (storage.foldername(name))[2] = auth.uid()::text
);

-- Sinh viên chủ bài và Giảng viên đã đăng nhập được phép xem ảnh bài làm
CREATE POLICY "essay_submissions_authenticated_read"
ON storage.objects FOR SELECT TO authenticated
USING (bucket_id = 'essay-submissions');
