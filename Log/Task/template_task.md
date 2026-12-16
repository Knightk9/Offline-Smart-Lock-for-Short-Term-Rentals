
# EXECUTION TASKS (`task.md`)

- **Active Question / Module:** <VD: Q2 - Air-Writing Stroke Processor>
- **Contract Ref (`R`):** `SPEC.md` (APPROVED) | **Target Device:** `Jetson Nano 4GB`
- **Sprint Window (`T`):** `YYYY-MM-DD` -> `YYYY-MM-DD`

---

## 1. In-Progress (Chỉ mở tối đa 1 task tại một thời điểm)

- [ ] **[TASK-002]** `<Động từ + Mục tiêu cụ thể (S)>`
  - **Target (`S`):** `<file/module chính>` (Không sửa file ngoài phạm vi)
  - **Verify (`M`):** `<Câu lệnh chạy test/benchmark + ngưỡng pass bắt buộc>`
  - **Depends on (`A`):** `[TASK-001]` | **Blocked by:** `None` (hoặc `[ISS-004]`)
  - **Budget (`T`):** `Due: YYYY-MM-DD` | `Cap: <= 3 debug cycles (nếu vượt -> xuất Issue báo Human)`

## 2. Backlog (Sắp xếp theo thứ tự ưu tiên)

- [ ] **[TASK-003]** `<Tên task tiếp theo>` — *Target:* `<file>` | *Verify:* `<cmd + metric>` | *Due:* `YYYY-MM-DD`
- [ ] **[TASK-004]** `<Tên task tiếp theo>` — *Target:* `<file>` | *Verify:* `<cmd + metric>` | *Due:* `YYYY-MM-DD`

## 3. Done (Chỉ giữ 3–5 task gần nhất + Bằng chứng chốt)

- [X] **[TASK-001]** Khởi tạo bộ dữ liệu test mẫu cho các ký tự đơn nét `{0, 2, 9}`
  - *Evidence (`M`):* `pytest tests/test_stroke.py` -> `4 passed in 0.18s` (Commit: `a1b2c3d`)
