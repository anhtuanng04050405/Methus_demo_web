-- ============================================================================
-- METHUS LMS (WEB) — FILE SQL HOÀN CHỈNH (finish.sql — Bản v8)
-- Khởi tạo trọn bộ 8 bảng PostgreSQL + Supabase Storage Bucket `essay-submissions`
-- + RLS + Triggers chống gian lận + RPC Auth/MSSV.
--
-- Hệ thống gồm 8 bảng PostgreSQL trên Supabase:
--   1. public.profiles          — Hồ sơ người dùng (Giảng viên / Sinh viên / Admin, MSSV 100001+)
--   2. public.courses           — Danh mục môn học / học phần
--   3. public.classes           — Lớp học do giảng viên phụ trách
--   4. public.class_students    — Danh sách sinh viên ghi danh trong lớp
--   5. public.assignments       — Bài tập / kíp thi (description JSONB cấu hình 3 phần, questions JSONB gồm TN/ĐS & Tự luận type="tl")
--   6. public.submissions       — Bài nộp tổng (quiz_answers có thứ tự, điểm 3 phần: auto/viva/essay, content JSONB)
--   7. public.interview_answers — Vấn đáp AI 2 phần (câu đúng thay số + câu sai tự luận viết tay nhiều ảnh / 4 ý Đ-S)
--   8. public.essay_submissions — Phần III · Tự luận viết tay (nhiều ảnh/câu, OCR/LaTeX, điểm AI & GV)
-- + Storage Bucket: `essay-submissions` (ảnh bài làm viết tay cho cả Bước 2 & Bước 3)
--
-- LƯU Ý KHI CHẠY:
--   - Chạy 1 lần duy nhất trong Supabase Dashboard -> SQL Editor -> New Query -> Run
--     để khởi tạo sạch toàn bộ schema (KHÔNG xoá auth.users; tự đồng bộ lại profiles).
--   - Nếu DB đã có dữ liệu thật muốn giữ lại, hãy chạy file:
--     `migration_v8_viva_essay_multi_image.sql` thay vì file này.
-- ============================================================================


-- ============================================================================
-- 1. DỌN DẸP CÁC ĐỐI TƯỢNG CŨ TRONG SCHEMA PUBLIC (KHÔNG ẢNH HƯỞNG auth.users)
-- ============================================================================
DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;

DROP FUNCTION IF EXISTS public.handle_new_user() CASCADE;
DROP FUNCTION IF EXISTS public.sync_profile_student_code() CASCADE;
DROP FUNCTION IF EXISTS public.set_updated_at() CASCADE;
DROP FUNCTION IF EXISTS public.guard_submission_fields() CASCADE;
DROP FUNCTION IF EXISTS public.guard_interview_answer_fields() CASCADE;
DROP FUNCTION IF EXISTS public.guard_essay_submission_fields() CASCADE;
DROP FUNCTION IF EXISTS public.guard_viva_answer_fields() CASCADE;
DROP FUNCTION IF EXISTS public.is_interview_submission_owner(UUID) CASCADE;
DROP FUNCTION IF EXISTS public.is_interview_submission_lecturer(UUID) CASCADE;
DROP FUNCTION IF EXISTS public.is_viva_submission_owner(UUID) CASCADE;
DROP FUNCTION IF EXISTS public.is_viva_submission_lecturer(UUID) CASCADE;
DROP FUNCTION IF EXISTS public.sync_initial_profile(TEXT, TEXT) CASCADE;
DROP FUNCTION IF EXISTS public.abort_unregistered_oauth_signin() CASCADE;
DROP FUNCTION IF EXISTS public.add_student_to_class_by_code(UUID, VARCHAR) CASCADE;
DROP FUNCTION IF EXISTS public.add_student_to_class_by_code(UUID, TEXT) CASCADE;
DROP FUNCTION IF EXISTS public.current_user_role() CASCADE;
DROP FUNCTION IF EXISTS public.is_class_lecturer(UUID) CASCADE;
DROP FUNCTION IF EXISTS public.is_enrolled_in_class(UUID) CASCADE;
DROP FUNCTION IF EXISTS public.is_lecturer_of_my_class(UUID) CASCADE;
DROP FUNCTION IF EXISTS public.is_assignment_lecturer(UUID) CASCADE;
DROP FUNCTION IF EXISTS public.is_enrolled_in_assignment(UUID) CASCADE;
DROP FUNCTION IF EXISTS public.generate_6_digit_student_code() CASCADE;
DROP FUNCTION IF EXISTS public.generate_course_code() CASCADE;
DROP FUNCTION IF EXISTS public.generate_class_code() CASCADE;
DROP FUNCTION IF EXISTS public.generate_assignment_code() CASCADE;

DROP TABLE IF EXISTS public.essay_submissions CASCADE;
DROP TABLE IF EXISTS public.interview_answers CASCADE;
DROP TABLE IF EXISTS public.viva_answers CASCADE;
DROP TABLE IF EXISTS public.submissions CASCADE;
DROP TABLE IF EXISTS public.assignments CASCADE;
DROP TABLE IF EXISTS public.class_students CASCADE;
DROP TABLE IF EXISTS public.classes CASCADE;
DROP TABLE IF EXISTS public.courses CASCADE;
DROP TABLE IF EXISTS public.profiles CASCADE;

DROP SEQUENCE IF EXISTS public.student_code_seq CASCADE;
DROP SEQUENCE IF EXISTS public.course_code_seq CASCADE;
DROP SEQUENCE IF EXISTS public.class_code_seq CASCADE;
DROP SEQUENCE IF EXISTS public.assignment_code_seq CASCADE;


-- ============================================================================
-- 2. SEQUENCE TỰ TĂNG CHO MÃ SỐ SINH VIÊN (100001, 100002, 100003...)
-- ============================================================================
CREATE SEQUENCE public.student_code_seq
    START WITH 100001
    INCREMENT BY 1
    NO MAXVALUE
    CACHE 1;


-- ============================================================================
-- 3. TẠO 8 BẢNG DỮ LIỆU CHUẨN (SINGLE SOURCE OF TRUTH, JSONB & MULTI-IMAGE)
-- ============================================================================

-- 3.1. Bảng người dùng (Giảng viên, Sinh viên & Admin)
CREATE TABLE public.profiles (
    id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    email VARCHAR(255) UNIQUE NOT NULL,
    full_name VARCHAR(150) NOT NULL,
    avatar_url TEXT,
    role VARCHAR(20) NOT NULL DEFAULT 'student'
        CHECK (role IN ('student', 'lecturer', 'admin')),
    student_code BIGINT UNIQUE, -- Tự động cấp 100001+ khi role = 'student'
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT chk_student_code_by_role CHECK (
        (role = 'student' AND student_code IS NOT NULL) OR
        (role <> 'student' AND student_code IS NULL)
    )
);

-- 3.2. Bảng môn học / học phần
CREATE TABLE public.courses (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    course_code BIGINT GENERATED BY DEFAULT AS IDENTITY UNIQUE,
    name VARCHAR(150) NOT NULL,
    credits INT NOT NULL DEFAULT 3 CHECK (credits > 0),
    description TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- 3.3. Bảng lớp học
CREATE TABLE public.classes (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    class_code BIGINT GENERATED BY DEFAULT AS IDENTITY UNIQUE,
    course_id UUID REFERENCES public.courses(id) ON DELETE SET NULL,
    lecturer_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    name VARCHAR(150) NOT NULL,
    semester VARCHAR(20) NOT NULL,
    room VARCHAR(50),
    status VARCHAR(20) NOT NULL DEFAULT 'active'
        CHECK (status IN ('active', 'completed', 'archived')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- 3.4. Bảng trung gian N-N: Danh sách sinh viên ghi danh trong lớp
CREATE TABLE public.class_students (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    class_id UUID NOT NULL REFERENCES public.classes(id) ON DELETE CASCADE,
    student_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    added_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    status VARCHAR(20) NOT NULL DEFAULT 'active'
        CHECK (status IN ('active', 'removed', 'dropped')),
    enrolled_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT uq_class_student UNIQUE (class_id, student_id)
);

-- 3.5. Bảng bài tập / kíp thi
CREATE TABLE public.assignments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    assignment_code BIGINT GENERATED BY DEFAULT AS IDENTITY UNIQUE,
    class_id UUID NOT NULL REFERENCES public.classes(id) ON DELETE CASCADE,
    title VARCHAR(200) NOT NULL,
    description JSONB,
    questions JSONB NOT NULL DEFAULT '[]'::jsonb,
    due_date TIMESTAMPTZ,
    max_score NUMERIC(5,2) NOT NULL DEFAULT 10.00 CHECK (max_score > 0),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- 3.6. Bảng nộp bài & chấm điểm tổng 3 phần (TN/ĐS, Vấn đáp AI, Tự luận)
CREATE TABLE public.submissions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    assignment_id UUID NOT NULL REFERENCES public.assignments(id) ON DELETE CASCADE,
    student_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    file_url TEXT,
    content JSONB,
    quiz_answers JSONB NOT NULL DEFAULT '[]'::jsonb,
    auto_score NUMERIC(5,2) CHECK (auto_score IS NULL OR auto_score >= 0),
    submit_reason VARCHAR(30)
        CHECK (submit_reason IS NULL OR submit_reason IN ('manual', 'timeout', 'left_screen')),
    focus_violations INT NOT NULL DEFAULT 0 CHECK (focus_violations >= 0),
    viva_understanding_pct INT
        CHECK (viva_understanding_pct IS NULL OR (viva_understanding_pct >= 0 AND viva_understanding_pct <= 100)),
    score NUMERIC(5,2) CHECK (score IS NULL OR score >= 0),
    feedback TEXT,
    interview_completed BOOLEAN NOT NULL DEFAULT FALSE,
    interview_completed_at TIMESTAMPTZ,
    interview_score NUMERIC(5,2) CHECK (interview_score IS NULL OR interview_score >= 0),
    interview_ai_feedback TEXT,
    essay_score NUMERIC(5,2) CHECK (essay_score IS NULL OR essay_score >= 0),
    submitted_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT uq_assignment_student UNIQUE (assignment_id, student_id)
);

-- 3.7. Bảng chi tiết Vấn đáp AI (Bước 2 — 2 phần):
--   - `mode = 'repeat_objective'`: Câu làm đúng ở Bước 1 -> hỏi lại/thay số dạng Trắc nghiệm hoặc Đúng/Sai
--   - `mode = 'convert_essay'`: Câu làm sai ở Bước 1 -> chuyển thành Tự luận viết tay nhiều ảnh (giống Phần III);
--       nếu câu gốc là Đúng/Sai (`source_question_type = 'trueFalse'`) thì `sub_statements` lưu đủ 4 ý mệnh đề.
CREATE TABLE public.interview_answers (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    submission_id UUID NOT NULL REFERENCES public.submissions(id) ON DELETE CASCADE,
    question_number INT NOT NULL CHECK (question_number > 0),
    mode VARCHAR(30) NOT NULL DEFAULT 'repeat_objective'
        CHECK (mode IN ('repeat_objective', 'convert_essay')),
    source_question_number INT,
    source_question_type VARCHAR(20)
        CHECK (source_question_type IS NULL OR source_question_type IN ('singleChoice', 'trueFalse')),
    question_text TEXT NOT NULL DEFAULT '',
    sub_statements JSONB NOT NULL DEFAULT '[]'::jsonb,
    student_answer TEXT,
    images JSONB NOT NULL DEFAULT '[]'::jsonb,
    ocr_text TEXT,
    ocr_confidence INT
        CHECK (ocr_confidence IS NULL OR (ocr_confidence >= 0 AND ocr_confidence <= 100)),
    ocr_status VARCHAR(20)
        CHECK (ocr_status IS NULL OR ocr_status IN ('waiting', 'processing', 'needs_review', 'confirmed')),
    student_edited_ocr BOOLEAN NOT NULL DEFAULT FALSE,
    expected_answer TEXT,
    is_correct BOOLEAN,
    rating VARCHAR(20)
        CHECK (rating IS NULL OR rating IN ('dat', 'kha', 'can_cai_thien')),
    topic TEXT,
    ai_feedback TEXT,
    lecturer_feedback TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT uq_interview_submission_question UNIQUE (submission_id, question_number)
);

-- 3.8. Bảng chi tiết Tự luận viết tay (Phần III — hỗ trợ nhiều ảnh/câu + OCR/LaTeX + chấm AI/GV)
CREATE TABLE public.essay_submissions (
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


-- ============================================================================
-- 4. INDEXES TỐI ƯU TRUY VẤN
-- ============================================================================
CREATE INDEX idx_profiles_student_code ON public.profiles(student_code)
    WHERE student_code IS NOT NULL;
CREATE INDEX idx_profiles_role ON public.profiles(role);
CREATE INDEX idx_classes_lecturer_id ON public.classes(lecturer_id);
CREATE INDEX idx_classes_course_id ON public.classes(course_id);
CREATE INDEX idx_class_students_class_id ON public.class_students(class_id)
    WHERE status = 'active';
CREATE INDEX idx_class_students_student_id ON public.class_students(student_id)
    WHERE status = 'active';
CREATE INDEX idx_assignments_class_id ON public.assignments(class_id);
CREATE INDEX idx_submissions_assignment_id ON public.submissions(assignment_id);
CREATE INDEX idx_submissions_student_id ON public.submissions(student_id);
CREATE INDEX idx_interview_answers_submission_id ON public.interview_answers(submission_id);
CREATE INDEX idx_interview_answers_mode ON public.interview_answers(submission_id, mode);
CREATE INDEX idx_essay_submissions_submission_id ON public.essay_submissions(submission_id);


-- ============================================================================
-- 5. TRIGGERS ĐỒNG BỘ DỮ LIỆU, VAI TRÒ & MSSV
-- ============================================================================
CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    NEW.updated_at := NOW();
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_classes_set_updated_at
    BEFORE UPDATE ON public.classes
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE TRIGGER trg_interview_answers_set_updated_at
    BEFORE UPDATE ON public.interview_answers
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE TRIGGER trg_essay_submissions_set_updated_at
    BEFORE UPDATE ON public.essay_submissions
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE OR REPLACE FUNCTION public.sync_profile_student_code()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER SET search_path = public
AS $$
BEGIN
    NEW.role := LOWER(NULLIF(TRIM(COALESCE(NEW.role, '')), ''));
    IF NEW.role IS NULL OR NEW.role NOT IN ('student', 'lecturer', 'admin') THEN
        NEW.role := 'student';
    END IF;

    IF NEW.role = 'student' THEN
        IF NEW.student_code IS NULL THEN
            NEW.student_code := nextval('public.student_code_seq');
        END IF;
    ELSE
        NEW.student_code := NULL;
    END IF;

    IF TG_OP = 'UPDATE' THEN
        NEW.updated_at := NOW();
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_profiles_sync_student_code
    BEFORE INSERT OR UPDATE ON public.profiles
    FOR EACH ROW EXECUTE FUNCTION public.sync_profile_student_code();

CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER SET search_path = public
AS $$
DECLARE
    v_provider TEXT;
    v_registered_flag BOOLEAN;
    v_role VARCHAR(20);
    v_full_name VARCHAR(150);
    v_avatar_url TEXT;
    v_email VARCHAR(255);
BEGIN
    v_provider := LOWER(COALESCE(NEW.raw_app_meta_data->>'provider', 'email'));
    v_registered_flag := COALESCE((NEW.raw_user_meta_data->>'registered_in_app')::BOOLEAN, false);

    IF v_provider <> 'email' AND NOT v_registered_flag THEN
        RETURN NEW;
    END IF;

    v_role := LOWER(NULLIF(TRIM(COALESCE(NEW.raw_user_meta_data->>'role', '')), ''));
    IF v_role IS NULL OR v_role NOT IN ('student', 'lecturer', 'admin') THEN
        v_role := 'student';
    END IF;

    v_email := COALESCE(
        NULLIF(TRIM(COALESCE(NEW.email, '')), ''),
        NEW.id::TEXT || '@no-email.local'
    );

    v_full_name := LEFT(
        COALESCE(
            NULLIF(TRIM(COALESCE(NEW.raw_user_meta_data->>'full_name', '')), ''),
            NULLIF(TRIM(COALESCE(NEW.raw_user_meta_data->>'name', '')), ''),
            NULLIF(split_part(v_email, '@', 1), ''),
            'Người dùng'
        ),
        150
    );

    v_avatar_url := COALESCE(
        NULLIF(TRIM(COALESCE(NEW.raw_user_meta_data->>'avatar_url', '')), ''),
        NULLIF(TRIM(COALESCE(NEW.raw_user_meta_data->>'picture', '')), '')
    );

    INSERT INTO public.profiles (id, email, full_name, avatar_url, role)
    VALUES (NEW.id, v_email, v_full_name, v_avatar_url, v_role)
    ON CONFLICT DO NOTHING;

    RETURN NEW;
END;
$$;

CREATE TRIGGER on_auth_user_created
    AFTER INSERT ON auth.users
    FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

-- Đồng bộ lại các tài khoản đã có sẵn trong auth.users vào public.profiles
INSERT INTO public.profiles (id, email, full_name, avatar_url, role)
SELECT
    u.id,
    COALESCE(NULLIF(TRIM(COALESCE(u.email, '')), ''), u.id::TEXT || '@no-email.local'),
    LEFT(
        COALESCE(
            NULLIF(TRIM(COALESCE(u.raw_user_meta_data->>'full_name', '')), ''),
            NULLIF(TRIM(COALESCE(u.raw_user_meta_data->>'name', '')), ''),
            NULLIF(split_part(COALESCE(u.email, ''), '@', 1), ''),
            'Người dùng'
        ),
        150
    ),
    COALESCE(
        NULLIF(TRIM(COALESCE(u.raw_user_meta_data->>'avatar_url', '')), ''),
        NULLIF(TRIM(COALESCE(u.raw_user_meta_data->>'picture', '')), '')
    ),
    CASE
        WHEN LOWER(TRIM(COALESCE(u.raw_user_meta_data->>'role', ''))) IN ('student', 'lecturer', 'admin')
            THEN LOWER(TRIM(u.raw_user_meta_data->>'role'))
        ELSE 'student'
    END
FROM auth.users AS u
ORDER BY u.created_at ASC
ON CONFLICT DO NOTHING;


-- ============================================================================
-- 6. HÀM HELPER PHÂN QUYỀN & TRIGGERS BẢO VỆ BÀI LÀM (SECURITY DEFINER)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.current_user_role()
RETURNS VARCHAR(20)
LANGUAGE sql
STABLE
SECURITY DEFINER SET search_path = public
AS $$
    SELECT role FROM public.profiles WHERE id = auth.uid() LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION public.is_class_lecturer(p_class_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER SET search_path = public
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.classes c
        WHERE c.id = p_class_id
          AND (
              c.lecturer_id = auth.uid()
              OR public.current_user_role() = 'admin'
          )
    );
$$;

CREATE OR REPLACE FUNCTION public.is_enrolled_in_class(p_class_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER SET search_path = public
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.class_students cs
        WHERE cs.class_id = p_class_id
          AND cs.student_id = auth.uid()
          AND cs.status = 'active'
    );
$$;

CREATE OR REPLACE FUNCTION public.is_lecturer_of_my_class(p_lecturer_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER SET search_path = public
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.classes c
        JOIN public.class_students cs ON cs.class_id = c.id
        WHERE c.lecturer_id = p_lecturer_id
          AND cs.student_id = auth.uid()
          AND cs.status = 'active'
    );
$$;

CREATE OR REPLACE FUNCTION public.is_assignment_lecturer(p_assignment_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER SET search_path = public
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.assignments a
        WHERE a.id = p_assignment_id
          AND public.is_class_lecturer(a.class_id)
    );
$$;

CREATE OR REPLACE FUNCTION public.is_enrolled_in_assignment(p_assignment_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER SET search_path = public
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.assignments a
        WHERE a.id = p_assignment_id
          AND public.is_enrolled_in_class(a.class_id)
    );
$$;

CREATE OR REPLACE FUNCTION public.is_interview_submission_owner(p_submission_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER SET search_path = public
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.submissions s
        WHERE s.id = p_submission_id
          AND s.student_id = auth.uid()
    );
$$;

CREATE OR REPLACE FUNCTION public.is_interview_submission_lecturer(p_submission_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER SET search_path = public
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.submissions s
        WHERE s.id = p_submission_id
          AND public.is_assignment_lecturer(s.assignment_id)
    );
$$;

-- Trigger bảo vệ kết quả thi & điểm số trên `public.submissions`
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
            NEW.file_url := OLD.file_url;
            NEW.content := OLD.content;
            NEW.quiz_answers := OLD.quiz_answers;
            NEW.auto_score := OLD.auto_score;
            NEW.submit_reason := OLD.submit_reason;
            NEW.submitted_at := OLD.submitted_at;
            NEW.focus_violations := OLD.focus_violations;
            NEW.viva_understanding_pct := OLD.viva_understanding_pct;

            NEW.score := OLD.score;
            NEW.feedback := OLD.feedback;
            NEW.interview_score := OLD.interview_score;
            NEW.interview_ai_feedback := OLD.interview_ai_feedback;
            NEW.essay_score := OLD.essay_score;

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

CREATE TRIGGER trg_submissions_guard_fields
    BEFORE INSERT OR UPDATE ON public.submissions
    FOR EACH ROW EXECUTE FUNCTION public.guard_submission_fields();

-- Trigger bảo vệ điểm/đánh giá trên `public.interview_answers`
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

CREATE TRIGGER trg_interview_answers_guard_fields
    BEFORE INSERT OR UPDATE ON public.interview_answers
    FOR EACH ROW EXECUTE FUNCTION public.guard_interview_answer_fields();

-- Trigger bảo vệ điểm chấm trên `public.essay_submissions`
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

CREATE TRIGGER trg_essay_submissions_guard_fields
    BEFORE INSERT OR UPDATE ON public.essay_submissions
    FOR EACH ROW EXECUTE FUNCTION public.guard_essay_submission_fields();


-- ============================================================================
-- 7. HÀM RPC CHO AUTH VAI TRÒ & THÊM SINH VIÊN VÀO LỚP THEO MSSV
-- ============================================================================
CREATE OR REPLACE FUNCTION public.sync_initial_profile(
    p_role TEXT DEFAULT NULL,
    p_full_name TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER SET search_path = public
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_user RECORD;
    v_profile public.profiles%ROWTYPE;
    v_requested_role VARCHAR(20);
    v_has_activity BOOLEAN;
BEGIN
    IF v_uid IS NULL THEN
        RETURN jsonb_build_object('success', false, 'error', 'UNAUTHENTICATED');
    END IF;

    v_requested_role := LOWER(NULLIF(TRIM(COALESCE(p_role, '')), ''));
    IF v_requested_role NOT IN ('student', 'lecturer') THEN
        v_requested_role := NULL;
    END IF;

    SELECT * INTO v_profile FROM public.profiles WHERE id = v_uid;

    IF NOT FOUND THEN
        SELECT id, email, raw_user_meta_data INTO v_user
        FROM auth.users WHERE id = v_uid;

        INSERT INTO public.profiles (id, email, full_name, avatar_url, role)
        VALUES (
            v_uid,
            COALESCE(NULLIF(TRIM(COALESCE(v_user.email, '')), ''), v_uid::TEXT || '@no-email.local'),
            LEFT(
                COALESCE(
                    NULLIF(TRIM(COALESCE(p_full_name, '')), ''),
                    NULLIF(TRIM(COALESCE(v_user.raw_user_meta_data->>'full_name', '')), ''),
                    NULLIF(TRIM(COALESCE(v_user.raw_user_meta_data->>'name', '')), ''),
                    NULLIF(split_part(COALESCE(v_user.email, ''), '@', 1), ''),
                    'Người dùng'
                ),
                150
            ),
            COALESCE(
                NULLIF(TRIM(COALESCE(v_user.raw_user_meta_data->>'avatar_url', '')), ''),
                NULLIF(TRIM(COALESCE(v_user.raw_user_meta_data->>'picture', '')), '')
            ),
            COALESCE(
                v_requested_role,
                CASE
                    WHEN LOWER(TRIM(COALESCE(v_user.raw_user_meta_data->>'role', ''))) IN ('student', 'lecturer', 'admin')
                        THEN LOWER(TRIM(v_user.raw_user_meta_data->>'role'))
                    ELSE 'student'
                END
            )
        )
        RETURNING * INTO v_profile;

        BEGIN
            UPDATE auth.users
            SET raw_user_meta_data = COALESCE(raw_user_meta_data, '{}'::jsonb)
                || jsonb_build_object('role', v_profile.role, 'registered_in_app', true)
            WHERE id = v_uid;
        EXCEPTION WHEN insufficient_privilege THEN
            NULL;
        END;

        RETURN jsonb_build_object('success', true, 'profile', to_jsonb(v_profile));
    END IF;

    IF v_requested_role IS NOT NULL
       AND v_profile.role <> v_requested_role
       AND v_profile.role <> 'admin'
       AND v_profile.created_at >= NOW() - INTERVAL '10 minutes'
    THEN
        SELECT (
            EXISTS (SELECT 1 FROM public.classes WHERE lecturer_id = v_uid)
            OR EXISTS (SELECT 1 FROM public.class_students WHERE student_id = v_uid)
            OR EXISTS (SELECT 1 FROM public.submissions WHERE student_id = v_uid)
        ) INTO v_has_activity;

        IF NOT v_has_activity THEN
            UPDATE public.profiles
            SET
                role = v_requested_role,
                full_name = COALESCE(NULLIF(TRIM(COALESCE(p_full_name, '')), ''), full_name)
            WHERE id = v_uid
            RETURNING * INTO v_profile;

            BEGIN
                UPDATE auth.users
                SET raw_user_meta_data = COALESCE(raw_user_meta_data, '{}'::jsonb)
                    || jsonb_build_object('role', v_requested_role, 'registered_in_app', true)
                WHERE id = v_uid;
            EXCEPTION WHEN insufficient_privilege THEN
                NULL;
            END;
        END IF;
    END IF;

    RETURN jsonb_build_object('success', true, 'profile', to_jsonb(v_profile));
END;
$$;

CREATE OR REPLACE FUNCTION public.abort_unregistered_oauth_signin()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER SET search_path = public
AS $$
DECLARE
    v_uid UUID := auth.uid();
BEGIN
    IF v_uid IS NULL THEN
        RETURN jsonb_build_object('success', false, 'error', 'UNAUTHENTICATED');
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.classes WHERE lecturer_id = v_uid)
       AND NOT EXISTS (SELECT 1 FROM public.class_students WHERE student_id = v_uid)
       AND NOT EXISTS (SELECT 1 FROM public.submissions WHERE student_id = v_uid)
    THEN
        DELETE FROM public.profiles
        WHERE id = v_uid
          AND created_at >= NOW() - INTERVAL '2 minutes';

        BEGIN
            DELETE FROM auth.users
            WHERE id = v_uid
              AND created_at >= NOW() - INTERVAL '2 minutes';
        EXCEPTION WHEN insufficient_privilege THEN
            NULL;
        END;
    END IF;

    RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION public.add_student_to_class_by_code(
    p_class_id UUID,
    p_student_code TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER SET search_path = public
AS $$
DECLARE
    v_lecturer_id UUID := auth.uid();
    v_clean_code TEXT := TRIM(COALESCE(p_student_code, ''));
    v_code_num BIGINT;
    v_student_record RECORD;
    v_existing_status VARCHAR(20);
BEGIN
    IF v_lecturer_id IS NULL THEN
        RETURN jsonb_build_object('success', false, 'error', 'UNAUTHENTICATED');
    END IF;

    IF NOT public.is_class_lecturer(p_class_id) THEN
        RETURN jsonb_build_object('success', false, 'error', 'UNAUTHORIZED_LECTURER');
    END IF;

    IF v_clean_code = '' OR v_clean_code !~ '^[0-9]+$' THEN
        RETURN jsonb_build_object('success', false, 'error', 'INVALID_STUDENT_CODE');
    END IF;

    v_code_num := v_clean_code::BIGINT;

    SELECT id, full_name, email, role, student_code, avatar_url
    INTO v_student_record
    FROM public.profiles
    WHERE student_code = v_code_num
      AND role = 'student';

    IF v_student_record.id IS NULL THEN
        RETURN jsonb_build_object('success', false, 'error', 'STUDENT_NOT_FOUND');
    END IF;

    SELECT status INTO v_existing_status
    FROM public.class_students
    WHERE class_id = p_class_id
      AND student_id = v_student_record.id;

    INSERT INTO public.class_students (class_id, student_id, added_by, status)
    VALUES (p_class_id, v_student_record.id, v_lecturer_id, 'active')
    ON CONFLICT (class_id, student_id)
    DO UPDATE SET
        status = 'active',
        added_by = v_lecturer_id,
        enrolled_at = NOW();

    RETURN jsonb_build_object(
        'success', true,
        'already_enrolled', (v_existing_status = 'active'),
        'reactivated', (v_existing_status IS NOT NULL AND v_existing_status <> 'active'),
        'student', jsonb_build_object(
            'id', v_student_record.id,
            'full_name', v_student_record.full_name,
            'email', v_student_record.email,
            'role', v_student_record.role,
            'student_code', v_student_record.student_code,
            'avatar_url', v_student_record.avatar_url
        )
    );
END;
$$;


-- ============================================================================
-- 8. ROW LEVEL SECURITY (RLS) CHO 8 BẢNG
-- ============================================================================
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.courses ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.classes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.class_students ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.submissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.interview_answers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.essay_submissions ENABLE ROW LEVEL SECURITY;

-- 8.1. profiles
CREATE POLICY "profiles_select_self_or_authorized"
    ON public.profiles FOR SELECT TO authenticated
    USING (
        id = auth.uid()
        OR public.current_user_role() = 'admin'
        OR (public.current_user_role() = 'lecturer' AND role = 'student')
        OR (role = 'lecturer' AND public.is_lecturer_of_my_class(id))
    );

CREATE POLICY "profiles_update_self"
    ON public.profiles FOR UPDATE TO authenticated
    USING (id = auth.uid() OR public.current_user_role() = 'admin')
    WITH CHECK (
        (id = auth.uid() AND role = public.current_user_role())
        OR public.current_user_role() = 'admin'
    );

CREATE POLICY "profiles_delete_admin_only"
    ON public.profiles FOR DELETE TO authenticated
    USING (public.current_user_role() = 'admin');

-- 8.2. courses
CREATE POLICY "courses_select_authenticated"
    ON public.courses FOR SELECT TO authenticated
    USING (true);

CREATE POLICY "courses_manage_lecturers"
    ON public.courses FOR ALL TO authenticated
    USING (public.current_user_role() IN ('lecturer', 'admin'))
    WITH CHECK (public.current_user_role() IN ('lecturer', 'admin'));

-- 8.3. classes
CREATE POLICY "classes_select_lecturer_or_enrolled"
    ON public.classes FOR SELECT TO authenticated
    USING (
        lecturer_id = auth.uid()
        OR public.is_enrolled_in_class(id)
        OR public.current_user_role() = 'admin'
    );

CREATE POLICY "classes_insert_lecturer"
    ON public.classes FOR INSERT TO authenticated
    WITH CHECK (
        public.current_user_role() IN ('lecturer', 'admin')
        AND (lecturer_id = auth.uid() OR public.current_user_role() = 'admin')
    );

CREATE POLICY "classes_update_lecturer"
    ON public.classes FOR UPDATE TO authenticated
    USING (lecturer_id = auth.uid() OR public.current_user_role() = 'admin')
    WITH CHECK (lecturer_id = auth.uid() OR public.current_user_role() = 'admin');

CREATE POLICY "classes_delete_lecturer"
    ON public.classes FOR DELETE TO authenticated
    USING (lecturer_id = auth.uid() OR public.current_user_role() = 'admin');

-- 8.4. class_students
CREATE POLICY "class_students_select"
    ON public.class_students FOR SELECT TO authenticated
    USING (
        student_id = auth.uid()
        OR public.is_class_lecturer(class_id)
    );

CREATE POLICY "class_students_manage_lecturer"
    ON public.class_students FOR ALL TO authenticated
    USING (public.is_class_lecturer(class_id))
    WITH CHECK (public.is_class_lecturer(class_id));

-- 8.5. assignments
CREATE POLICY "assignments_select"
    ON public.assignments FOR SELECT TO authenticated
    USING (
        public.is_class_lecturer(class_id)
        OR public.is_enrolled_in_class(class_id)
    );

CREATE POLICY "assignments_manage_lecturer"
    ON public.assignments FOR ALL TO authenticated
    USING (public.is_class_lecturer(class_id))
    WITH CHECK (public.is_class_lecturer(class_id));

-- 8.6. submissions
CREATE POLICY "submissions_select"
    ON public.submissions FOR SELECT TO authenticated
    USING (
        student_id = auth.uid()
        OR public.is_assignment_lecturer(assignment_id)
    );

CREATE POLICY "submissions_insert_student"
    ON public.submissions FOR INSERT TO authenticated
    WITH CHECK (
        student_id = auth.uid()
        AND public.is_enrolled_in_assignment(assignment_id)
    );

CREATE POLICY "submissions_update_student_or_lecturer"
    ON public.submissions FOR UPDATE TO authenticated
    USING (
        student_id = auth.uid()
        OR public.is_assignment_lecturer(assignment_id)
    )
    WITH CHECK (
        student_id = auth.uid()
        OR public.is_assignment_lecturer(assignment_id)
    );

CREATE POLICY "submissions_delete_student_or_lecturer"
    ON public.submissions FOR DELETE TO authenticated
    USING (
        student_id = auth.uid()
        OR public.is_assignment_lecturer(assignment_id)
    );

-- 8.7. interview_answers
CREATE POLICY "interview_answers_select"
    ON public.interview_answers FOR SELECT TO authenticated
    USING (
        public.is_interview_submission_owner(submission_id)
        OR public.is_interview_submission_lecturer(submission_id)
    );

CREATE POLICY "interview_answers_insert"
    ON public.interview_answers FOR INSERT TO authenticated
    WITH CHECK (
        public.is_interview_submission_owner(submission_id)
        OR public.is_interview_submission_lecturer(submission_id)
    );

CREATE POLICY "interview_answers_update"
    ON public.interview_answers FOR UPDATE TO authenticated
    USING (
        public.is_interview_submission_owner(submission_id)
        OR public.is_interview_submission_lecturer(submission_id)
    )
    WITH CHECK (
        public.is_interview_submission_owner(submission_id)
        OR public.is_interview_submission_lecturer(submission_id)
    );

CREATE POLICY "interview_answers_delete_lecturer"
    ON public.interview_answers FOR DELETE TO authenticated
    USING (public.is_interview_submission_lecturer(submission_id));

-- 8.8. essay_submissions
CREATE POLICY "essay_submissions_select"
    ON public.essay_submissions FOR SELECT TO authenticated
    USING (
        public.is_interview_submission_owner(submission_id)
        OR public.is_interview_submission_lecturer(submission_id)
    );

CREATE POLICY "essay_submissions_insert"
    ON public.essay_submissions FOR INSERT TO authenticated
    WITH CHECK (
        public.is_interview_submission_owner(submission_id)
        OR public.is_interview_submission_lecturer(submission_id)
    );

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

CREATE POLICY "essay_submissions_delete_lecturer"
    ON public.essay_submissions FOR DELETE TO authenticated
    USING (public.is_interview_submission_lecturer(submission_id));


-- ============================================================================
-- 9. SUPABASE STORAGE BUCKET `essay-submissions` (ẢNH BÀI LÀM VIẾT TAY)
-- ============================================================================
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


-- ============================================================================
-- 10. CẤP QUYỀN THỰC THI CHO SUPABASE ROLES
-- ============================================================================
GRANT USAGE ON SCHEMA public TO anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO authenticated;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO authenticated;

GRANT EXECUTE ON FUNCTION public.current_user_role() TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_class_lecturer(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_enrolled_in_class(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_lecturer_of_my_class(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_assignment_lecturer(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_enrolled_in_assignment(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_interview_submission_owner(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_interview_submission_lecturer(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.sync_initial_profile(TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.abort_unregistered_oauth_signin() TO authenticated;
GRANT EXECUTE ON FUNCTION public.add_student_to_class_by_code(UUID, TEXT) TO authenticated;


-- ============================================================================
-- 11. DỮ LIỆU MÔN HỌC MẪU
-- ============================================================================
INSERT INTO public.courses (name, credits, description)
VALUES
    ('Giải tích 1', 4, 'Giới hạn, liên tục, đạo hàm, vi phân và tích phân hàm một biến'),
    ('Giải tích 2', 4, 'Hàm nhiều biến, tích phân bội, tích phân đường/mặt và chuỗi số'),
    ('Đại số tuyến tính', 3, 'Ma trận, định thức, hệ phương trình tuyến tính và không gian vectơ');
