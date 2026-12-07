-- ============================================================================
-- METHUS LMS — MIGRATION V8: VẤN ĐÁP AI TỰ LUẬN 4 Ý + NHIỀU ẢNH / CÂU + BẢNG TỰ LUẬN
-- Dùng khi DB đã chạy finish.sql cũ và muốn NÂNG CẤP KHÔNG MẤT DỮ LIỆU.
-- Chạy trong Supabase Dashboard -> SQL Editor -> New Query -> Run
-- ============================================================================

-- 1. Bổ sung cột thống kê & điểm tự luận trên `public.submissions`
ALTER TABLE public.submissions
    ADD COLUMN IF NOT EXISTS essay_score NUMERIC(5,2)
        CHECK (essay_score IS NULL OR essay_score >= 0),
    ADD COLUMN IF NOT EXISTS focus_violations INT NOT NULL DEFAULT 0
        CHECK (focus_violations >= 0),
    ADD COLUMN IF NOT EXISTS viva_understanding_pct INT
        CHECK (viva_understanding_pct IS NULL OR (viva_understanding_pct >= 0 AND viva_understanding_pct <= 100));

-- Cập nhật trigger bảo vệ `public.submissions` (khóa thêm cột `essay_score` đối với sinh viên)
CREATE OR REPLACE FUNCTION public.guard_submission_fields()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER SET search_path = public
AS $$
BEGIN
    IF auth.uid() IS NOT NULL AND public.current_user_role() = 'student' THEN
        IF TG_OP = 'INSERT' THEN
            NEW.score := NULL;
            NEW.feedback := NULL;
            NEW.interview_score := NULL;
            NEW.interview_ai_feedback := NULL;
            NEW.essay_score := NULL;
        ELSIF TG_OP = 'UPDATE' THEN
            -- Khoá cứng bài trắc nghiệm & metadata đã nộp
            NEW.file_url := OLD.file_url;
            NEW.content := OLD.content;
            NEW.quiz_answers := OLD.quiz_answers;
            NEW.auto_score := OLD.auto_score;
            NEW.submit_reason := OLD.submit_reason;
            NEW.submitted_at := OLD.submitted_at;
            NEW.focus_violations := OLD.focus_violations;
            NEW.viva_understanding_pct := OLD.viva_understanding_pct;

            -- Khoá cứng điểm & nhận xét của giảng viên / AI
            NEW.score := OLD.score;
            NEW.feedback := OLD.feedback;
            NEW.interview_score := OLD.interview_score;
            NEW.interview_ai_feedback := OLD.interview_ai_feedback;
            NEW.essay_score := OLD.essay_score;

            -- Chỉ cho phép hoàn thành vấn đáp 1 lần (FALSE -> TRUE), không cho mở lại
            IF OLD.interview_completed = TRUE THEN
                NEW.interview_completed := TRUE;
                NEW.interview_completed_at := OLD.interview_completed_at;
            ELSIF NEW.interview_completed = TRUE THEN
                NEW.interview_completed_at := COALESCE(NEW.interview_completed_at, NOW());
            END IF;
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

-- 2. Nâng cấp bảng `public.interview_answers` để lưu:
--    - Chế độ câu vấn đáp (`repeat_objective`: câu đúng thay số | `convert_essay`: câu sai làm tự luận viết tay)
--    - Câu gốc Đúng/Sai làm sai kèm đầy đủ 4 ý mệnh đề (`sub_statements` JSONB)
--    - Nhiều ảnh bài viết tay trong 1 câu (`images` JSONB mảng đối tượng ảnh Cloud)
--    - Bản đọc công thức OCR / LaTeX + trạng thái xác nhận của sinh viên
ALTER TABLE public.interview_answers
    ADD COLUMN IF NOT EXISTS mode VARCHAR(30) NOT NULL DEFAULT 'repeat_objective'
        CHECK (mode IN ('repeat_objective', 'convert_essay')),
    ADD COLUMN IF NOT EXISTS source_question_number INT,
    ADD COLUMN IF NOT EXISTS source_question_type VARCHAR(20)
        CHECK (source_question_type IS NULL OR source_question_type IN ('singleChoice', 'trueFalse')),
    ADD COLUMN IF NOT EXISTS sub_statements JSONB NOT NULL DEFAULT '[]'::jsonb,
    ADD COLUMN IF NOT EXISTS images JSONB NOT NULL DEFAULT '[]'::jsonb,
    ADD COLUMN IF NOT EXISTS ocr_text TEXT,
    ADD COLUMN IF NOT EXISTS ocr_confidence INT
        CHECK (ocr_confidence IS NULL OR (ocr_confidence >= 0 AND ocr_confidence <= 100)),
    ADD COLUMN IF NOT EXISTS ocr_status VARCHAR(20)
        CHECK (ocr_status IS NULL OR ocr_status IN ('waiting', 'processing', 'needs_review', 'confirmed')),
    ADD COLUMN IF NOT EXISTS student_edited_ocr BOOLEAN NOT NULL DEFAULT FALSE,
    ADD COLUMN IF NOT EXISTS rating VARCHAR(20)
        CHECK (rating IS NULL OR rating IN ('dat', 'kha', 'can_cai_thien')),
    ADD COLUMN IF NOT EXISTS topic TEXT;

CREATE INDEX IF NOT EXISTS idx_interview_answers_mode
    ON public.interview_answers(submission_id, mode);

-- Cập nhật trigger bảo vệ `public.interview_answers`:
-- Sinh viên được lưu bài làm (kể cả nhiều ảnh viết tay + bản đọc OCR + 4 ý Đ/S),
-- nhưng không thể tự sửa kết quả chấm (`expected_answer`, `is_correct`, `ai_feedback`, `lecturer_feedback`, `rating`).
CREATE OR REPLACE FUNCTION public.guard_interview_answer_fields()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER SET search_path = public
AS $$
BEGIN
    IF auth.uid() IS NOT NULL AND public.current_user_role() = 'student' THEN
        IF TG_OP = 'INSERT' THEN
            NEW.expected_answer := NULL;
            NEW.is_correct := NULL;
            NEW.ai_feedback := NULL;
            NEW.lecturer_feedback := NULL;
            NEW.rating := NULL;
        ELSIF TG_OP = 'UPDATE' THEN
            NEW.expected_answer := OLD.expected_answer;
            NEW.is_correct := OLD.is_correct;
            NEW.ai_feedback := OLD.ai_feedback;
            NEW.lecturer_feedback := OLD.lecturer_feedback;
            NEW.rating := OLD.rating;
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

-- 3. Bảng mới `public.essay_submissions` — Lưu chi tiết Phần III · Tự luận viết tay (hỗ trợ nhiều ảnh/câu)
CREATE TABLE IF NOT EXISTS public.essay_submissions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    submission_id UUID NOT NULL REFERENCES public.submissions(id) ON DELETE CASCADE,
    question_number INT NOT NULL CHECK (question_number > 0),
    question_text TEXT NOT NULL DEFAULT '',
    images JSONB NOT NULL DEFAULT '[]'::jsonb,
    ocr_text TEXT NOT NULL DEFAULT '',
    ocr_confidence INT
        CHECK (ocr_confidence IS NULL OR (ocr_confidence >= 0 AND ocr_confidence <= 100)),
    ocr_status VARCHAR(20) NOT NULL DEFAULT 'waiting'
        CHECK (ocr_status IN ('waiting', 'processing', 'needs_review', 'confirmed')),
    student_edited_ocr BOOLEAN NOT NULL DEFAULT FALSE,
    confirmed_at TIMESTAMPTZ,
    max_points NUMERIC(5,2) CHECK (max_points IS NULL OR max_points >= 0),
    ai_suggested_score NUMERIC(5,2) CHECK (ai_suggested_score IS NULL OR ai_suggested_score >= 0),
    ai_rationale TEXT,
    lecturer_score NUMERIC(5,2) CHECK (lecturer_score IS NULL OR lecturer_score >= 0),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT uq_essay_submission_question UNIQUE (submission_id, question_number)
);

CREATE INDEX IF NOT EXISTS idx_essay_submissions_submission_id
    ON public.essay_submissions(submission_id);

DROP TRIGGER IF EXISTS trg_essay_submissions_set_updated_at ON public.essay_submissions;
CREATE TRIGGER trg_essay_submissions_set_updated_at
    BEFORE UPDATE ON public.essay_submissions
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- Trigger bảo vệ điểm chấm Tự luận: sinh viên không được tự điền/sửa điểm AI hay điểm Giảng viên
CREATE OR REPLACE FUNCTION public.guard_essay_submission_fields()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER SET search_path = public
AS $$
BEGIN
    IF auth.uid() IS NOT NULL AND public.current_user_role() = 'student' THEN
        IF TG_OP = 'INSERT' THEN
            NEW.ai_suggested_score := NULL;
            NEW.ai_rationale := NULL;
            NEW.lecturer_score := NULL;
        ELSIF TG_OP = 'UPDATE' THEN
            NEW.ai_suggested_score := OLD.ai_suggested_score;
            NEW.ai_rationale := OLD.ai_rationale;
            NEW.lecturer_score := OLD.lecturer_score;
            NEW.max_points := OLD.max_points;
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_essay_submissions_guard_fields ON public.essay_submissions;
CREATE TRIGGER trg_essay_submissions_guard_fields
    BEFORE INSERT OR UPDATE ON public.essay_submissions
    FOR EACH ROW EXECUTE FUNCTION public.guard_essay_submission_fields();

ALTER TABLE public.essay_submissions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "essay_submissions_select" ON public.essay_submissions;
CREATE POLICY "essay_submissions_select"
    ON public.essay_submissions FOR SELECT TO authenticated
    USING (
        public.is_interview_submission_owner(submission_id)
        OR public.is_interview_submission_lecturer(submission_id)
    );

DROP POLICY IF EXISTS "essay_submissions_insert" ON public.essay_submissions;
CREATE POLICY "essay_submissions_insert"
    ON public.essay_submissions FOR INSERT TO authenticated
    WITH CHECK (
        public.is_interview_submission_owner(submission_id)
        OR public.is_interview_submission_lecturer(submission_id)
    );

DROP POLICY IF EXISTS "essay_submissions_update" ON public.essay_submissions;
CREATE POLICY "essay_submissions_update"
    ON public.essay_submissions FOR UPDATE TO authenticated
    USING (
        public.is_interview_submission_owner(submission_id)
        OR public.is_interview_submission_lecturer(submission_id)
    )
    WITH CHECK (
        public.is_interview_submission_owner(submission_id)
        OR public.is_interview_submission_lecturer(submission_id)
    );

DROP POLICY IF EXISTS "essay_submissions_delete_lecturer" ON public.essay_submissions;
CREATE POLICY "essay_submissions_delete_lecturer"
    ON public.essay_submissions FOR DELETE TO authenticated
    USING (public.is_interview_submission_lecturer(submission_id));

GRANT SELECT, INSERT, UPDATE, DELETE ON public.essay_submissions TO authenticated;

-- 4. Supabase Storage Bucket `essay-submissions` cho cả ảnh Vấn đáp tự luận & Phần III Tự luận
--    Đường dẫn chuẩn: {assignmentId}/{studentId}/{essay|viva}_q{questionNumber}_{timestamp}_{pageIdx}_{fileName}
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

DROP POLICY IF EXISTS "essay_submissions_student_upload" ON storage.objects;
DROP POLICY IF EXISTS "essay_submissions_student_update" ON storage.objects;
DROP POLICY IF EXISTS "essay_submissions_student_delete" ON storage.objects;
DROP POLICY IF EXISTS "essay_submissions_authenticated_read" ON storage.objects;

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

CREATE POLICY "essay_submissions_student_delete"
ON storage.objects FOR DELETE TO authenticated
USING (
    bucket_id = 'essay-submissions'
    AND (storage.foldername(name))[2] = auth.uid()::text
);

CREATE POLICY "essay_submissions_authenticated_read"
ON storage.objects FOR SELECT TO authenticated
USING (bucket_id = 'essay-submissions');
