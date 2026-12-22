import { useCallback, useEffect, useMemo, useState } from "react";
import type { SupabaseClient, User } from "@supabase/supabase-js";
import { Activity, Bath, CalendarDays, Check, Clock3, Coffee, Download, LogIn, LogOut, ShieldCheck, Trash2, Users, Utensils } from "lucide-react";

type BreakKind = "tea" | "washroom" | "meal";
type Attendance = {
  id: string;
  user_id: string;
  employee_name: string;
  employee_email: string;
  attendance_date: string;
  check_in_at: string;
  check_out_at: string | null;
  break_started_at: string | null;
  break_seconds: number;
  break_type: BreakKind | null;
  tea_break_seconds: number;
  washroom_break_seconds: number;
  meal_break_seconds: number;
  scheduled_check_in_at: string | null;
  scheduled_check_out_at: string | null;
  shift_grace_minutes: number;
  time_zone: string;
};
type Member = { id: string; email: string; full_name: string; role: string; is_active: boolean };
type Grant = { user_id: string; can_access: boolean; can_view_team: boolean; can_view_reports: boolean; shift_start_time: string; shift_end_time: string; shift_grace_minutes: number; shift_work_days: number[]; time_zone: string };
type TeamGrant = { manager_user_id: string; employee_user_id: string };
type Props = { supabase: SupabaseClient | null; user: User; isAdmin: boolean; canManageAccess: boolean; notify: (message: string) => void };

const localParts = () => new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Kolkata", year: "numeric", month: "2-digit", day: "2-digit" }).format(new Date());
const currentMonth = () => localParts().slice(0, 7);
const currentDate = () => localParts();
const formatDuration = (seconds: number) => {
  const safe = Math.max(0, Math.floor(seconds));
  const hours = Math.floor(safe / 3600);
  const minutes = Math.floor((safe % 3600) / 60);
  return `${hours}h ${String(minutes).padStart(2, "0")}m`;
};
const breakLabels: Record<BreakKind, string> = { tea: "Tea", washroom: "Washroom", meal: "Lunch / dinner" };
const breakTotals = (row: Attendance, now: number) => {
  const tea = Number(row.tea_break_seconds ?? 0);
  const washroom = Number(row.washroom_break_seconds ?? 0);
  const meal = Number(row.meal_break_seconds ?? 0);
  const active = row.break_started_at ? Math.max(0, Math.floor((now - new Date(row.break_started_at).getTime()) / 1000)) : 0;
  const activeKind = row.break_type;
  const teaTotal = tea + (activeKind === "tea" ? active : 0);
  const washroomTotal = washroom + (activeKind === "washroom" ? active : 0);
  const mealTotal = meal + (activeKind === "meal" ? active : 0);
  const total = Number(row.break_seconds ?? 0) + active;
  return { tea: teaTotal, washroom: washroomTotal, meal: mealTotal, other: Math.max(0, total - teaTotal - washroomTotal - mealTotal), total };
};
const workedSeconds = (row: Attendance, now: number) => {
  const started = new Date(row.check_in_at).getTime();
  const finished = row.check_out_at ? new Date(row.check_out_at).getTime() : now;
  const activeBreak = row.break_started_at ? Math.max(0, finished - new Date(row.break_started_at).getTime()) / 1000 : 0;
  return Math.max(0, Math.floor((finished - started) / 1000 - Number(row.break_seconds ?? 0) - activeBreak));
};

export default function TimeHubWorkspace({ supabase, user, isAdmin, canManageAccess, notify }: Props) {
  const [month, setMonth] = useState(currentMonth);
  const [grant, setGrant] = useState<Grant | null>(null);
  const [members, setMembers] = useState<Member[]>([]);
  const [grants, setGrants] = useState<Grant[]>([]);
  const [teamGrants, setTeamGrants] = useState<TeamGrant[]>([]);
  const [attendance, setAttendance] = useState<Attendance[]>([]);
  const [todayAttendance, setTodayAttendance] = useState<Attendance | null>(null);
  const [employeeChoice, setEmployeeChoice] = useState<Record<string, string>>({});
  const [busy, setBusy] = useState(false);
  const [clock, setClock] = useState(Date.now());

  const load = useCallback(async () => {
    if (!supabase) return;
    const start = `${month}-01`;
    const nextMonth = new Date(`${start}T00:00:00`);
    nextMonth.setMonth(nextMonth.getMonth() + 1);
    const end = nextMonth.toLocaleDateString("en-CA", { timeZone: "Asia/Kolkata" });
    const [ownGrantResult, initialAttendanceResult, initialTodayResult] = await Promise.all([
      supabase.from("timehub_access").select("user_id,can_access,can_view_team,can_view_reports,shift_start_time,shift_end_time,shift_grace_minutes,shift_work_days,time_zone").eq("user_id", user.id).maybeSingle(),
      supabase.from("timehub_attendance").select("id,user_id,employee_name,employee_email,attendance_date,check_in_at,check_out_at,break_started_at,break_seconds,break_type,tea_break_seconds,washroom_break_seconds,meal_break_seconds,scheduled_check_in_at,scheduled_check_out_at,shift_grace_minutes,time_zone").gte("attendance_date", start).lt("attendance_date", end).order("attendance_date", { ascending: false }),
      supabase.from("timehub_attendance").select("id,user_id,employee_name,employee_email,attendance_date,check_in_at,check_out_at,break_started_at,break_seconds,break_type,tea_break_seconds,washroom_break_seconds,meal_break_seconds,scheduled_check_in_at,scheduled_check_out_at,shift_grace_minutes,time_zone").eq("user_id", user.id).eq("attendance_date", currentDate()).maybeSingle(),
    ]);
    let attendanceData = (initialAttendanceResult.data ?? []) as Attendance[];
    let attendanceError = initialAttendanceResult.error;
    let todayData = (initialTodayResult.data as Attendance | null) ?? null;
    let todayError = initialTodayResult.error;
    const missingBreakCategoryColumn = [attendanceError, todayError].some(error =>
      Boolean(error && /(?:break_type|tea_break_seconds|washroom_break_seconds|meal_break_seconds)/i.test(error.message)
        && /(?:does not exist|schema cache|could not find|not found)/i.test(error.message))
    );
    if (missingBreakCategoryColumn) {
      const legacyColumns = "id,user_id,employee_name,employee_email,attendance_date,check_in_at,check_out_at,break_started_at,break_seconds,scheduled_check_in_at,scheduled_check_out_at,shift_grace_minutes,time_zone";
      const [legacyAttendanceResult, legacyTodayResult] = await Promise.all([
        supabase.from("timehub_attendance").select(legacyColumns).gte("attendance_date", start).lt("attendance_date", end).order("attendance_date", { ascending: false }),
        supabase.from("timehub_attendance").select(legacyColumns).eq("user_id", user.id).eq("attendance_date", currentDate()).maybeSingle(),
      ]);
      attendanceData = (legacyAttendanceResult.data ?? []) as Attendance[];
      attendanceError = legacyAttendanceResult.error;
      todayData = (legacyTodayResult.data as Attendance | null) ?? null;
      todayError = legacyTodayResult.error;
    }
    setGrant((ownGrantResult.data as Grant | null) ?? null);
    if (attendanceError) notify(`Attendance could not be loaded: ${attendanceError.message}`);
    else if (todayError) notify(`Today’s attendance could not be loaded: ${todayError.message}`);
    setAttendance(attendanceData);
    setTodayAttendance(todayData);

    if (canManageAccess) {
      const [profileResult, grantsResult, teamResult] = await Promise.all([
        supabase.from("profiles").select("id,email,full_name,role,is_active").order("email"),
        supabase.from("timehub_access").select("user_id,can_access,can_view_team,can_view_reports,shift_start_time,shift_end_time,shift_grace_minutes,shift_work_days,time_zone"),
        supabase.from("timehub_team_access").select("manager_user_id,employee_user_id"),
      ]);
      setMembers((profileResult.data ?? []) as Member[]);
      setGrants((grantsResult.data ?? []) as Grant[]);
      setTeamGrants((teamResult.data ?? []) as TeamGrant[]);
    } else {
      const [profileResult, teamResult] = await Promise.all([
        supabase.from("profiles").select("id,email,full_name,role,is_active").order("email"),
        supabase.from("timehub_team_access").select("manager_user_id,employee_user_id").eq("manager_user_id", user.id),
      ]);
      setMembers((profileResult.data ?? []) as Member[]);
      setTeamGrants((teamResult.data ?? []) as TeamGrant[]);
    }
  }, [supabase, user.id, isAdmin, canManageAccess, month, notify]);

  useEffect(() => { void load(); }, [load]);
  useEffect(() => {
    const timer = window.setInterval(() => setClock(Date.now()), 1000);
    return () => window.clearInterval(timer);
  }, []);

  const ownAttendance = todayAttendance;
  const visibleRows = useMemo(() => {
    const allowed = new Set<string>([user.id]);
    if (isAdmin) attendance.forEach(row => allowed.add(row.user_id));
    if (grant?.can_view_team) teamGrants.filter(item => item.manager_user_id === user.id).forEach(item => allowed.add(item.employee_user_id));
    if (grant?.can_view_reports) attendance.forEach(row => allowed.add(row.user_id));
    return attendance.filter(row => allowed.has(row.user_id));
  }, [attendance, grant, isAdmin, members, teamGrants, user.id]);
  const monthlySeconds = visibleRows.reduce((sum, row) => sum + workedSeconds(row, clock), 0);
  const currentStatus = !ownAttendance ? "Not checked in" : ownAttendance.check_out_at ? "Checked out" : ownAttendance.break_started_at ? `On ${ownAttendance.break_type ? breakLabels[ownAttendance.break_type] : "uncategorized"} break` : "Working";
  const canTrackOwn = Boolean(grant?.can_access);

  const runAttendanceAction = async (action: "timehub_check_in" | "timehub_start_break" | "timehub_end_break" | "timehub_check_out", breakKind?: BreakKind) => {
    if (!supabase || !canTrackOwn) return notify("Ask an administrator to grant TimeHub access first.");
    setBusy(true);
    let legacyBreakFallback = false;
    let { error } = action === "timehub_start_break" ? await supabase.rpc(action, { break_kind: breakKind }) : await supabase.rpc(action);
    if (error && action === "timehub_start_break" && /(?:timehub_start_break|break_kind)/i.test(error.message)
      && /(?:function|schema cache|not found|does not exist)/i.test(error.message)) {
      const legacyResult = await supabase.rpc("timehub_start_break");
      error = legacyResult.error;
      legacyBreakFallback = !error;
    }
    setBusy(false);
    if (error) return notify(error.message);
    await load();
    notify(legacyBreakFallback
      ? "Break started. Category tracking will be available after the TimeHub break-category database migration."
      : action === "timehub_start_break" ? `${breakKind ? breakLabels[breakKind] : "Break"} break started.` : ({ timehub_check_in: "Checked in.", timehub_end_break: "Break ended.", timehub_check_out: "Checked out." } as const)[action]);
  };

  const changeGrant = async (memberId: string, patch: Partial<Grant>) => {
    if (!supabase || !canManageAccess) return;
    const current = grants.find(item => item.user_id === memberId);
    const next = {
      user_id: memberId,
      can_access: patch.can_access ?? current?.can_access ?? false,
      can_view_team: patch.can_view_team ?? current?.can_view_team ?? false,
      can_view_reports: patch.can_view_reports ?? current?.can_view_reports ?? false,
      shift_start_time: patch.shift_start_time ?? current?.shift_start_time ?? "09:00",
      shift_end_time: patch.shift_end_time ?? current?.shift_end_time ?? "18:00",
      shift_grace_minutes: patch.shift_grace_minutes ?? current?.shift_grace_minutes ?? 0,
      shift_work_days: patch.shift_work_days ?? current?.shift_work_days ?? [1,2,3,4,5],
      time_zone: patch.time_zone ?? current?.time_zone ?? "Asia/Kolkata",
      granted_by: user.id,
      updated_at: new Date().toISOString(),
    };
    const { error } = await supabase.from("timehub_access").upsert(next, { onConflict: "user_id" });
    if (error) return notify(`TimeHub access was not saved: ${error.message}`);
    await load();
    notify(patch.can_access === false ? "TimeHub access revoked." : "TimeHub access updated.");
    void supabase.functions.invoke("process-notification-outbox", { body: {} });
  };

  const addTeamMember = async (managerId: string) => {
    if (!supabase || !canManageAccess) return;
    const employeeId = employeeChoice[managerId];
    if (!employeeId) return notify("Choose an employee to assign.");
    const { error } = await supabase.from("timehub_team_access").upsert({ manager_user_id: managerId, employee_user_id: employeeId, granted_by: user.id }, { onConflict: "manager_user_id,employee_user_id" });
    if (error) return notify(`Team attendance access was not assigned: ${error.message}`);
    setEmployeeChoice(current => ({ ...current, [managerId]: "" }));
    await load();
    notify("Employee assigned to the manager’s TimeHub team.");
  };

  const removeTeamMember = async (grantToRemove: TeamGrant) => {
    if (!supabase || !canManageAccess) return;
    const { error } = await supabase.from("timehub_team_access").delete().eq("manager_user_id", grantToRemove.manager_user_id).eq("employee_user_id", grantToRemove.employee_user_id);
    if (error) return notify(`Team attendance access could not be removed: ${error.message}`);
    await load();
    notify("Employee removed from the manager’s TimeHub team.");
  };

  const deleteAttendance = async (row: Attendance) => {
    if (!supabase || !isAdmin) return;
    if (!window.confirm(`Delete attendance for ${row.employee_name} on ${row.attendance_date}? This removes the report record.`)) return;
    const { error } = await supabase.from("timehub_attendance").delete().eq("id", row.id);
    if (error) return notify(`Attendance could not be deleted: ${error.message}`);
    await load();
    notify("Attendance report record deleted.");
  };
  const exportAttendanceCsv = () => {
    const quote = (value: unknown) => `"${String(value ?? "").replaceAll('"', '""')}"`;
    const rows = [["Employee", "Email", "Date", "Status", "Shift start", "Check in", "Late minutes", "Check out", "Tea break minutes", "Washroom break minutes", "Lunch / dinner break minutes", "Other break minutes", "Total break minutes", "Worked hours"], ...visibleRows.map(row => {
      const late = row.scheduled_check_in_at ? Math.max(0, Math.floor((new Date(row.check_in_at).getTime() - new Date(row.scheduled_check_in_at).getTime() - Number(row.shift_grace_minutes || 0) * 60000) / 60000)) : 0;
      const breaks = breakTotals(row, clock);
      return [row.employee_name, row.employee_email, row.attendance_date, row.check_out_at ? "Complete" : row.break_started_at ? "On break" : "Working", row.scheduled_check_in_at ? new Date(row.scheduled_check_in_at).toLocaleTimeString([], {hour:"2-digit",minute:"2-digit"}) : "", new Date(row.check_in_at).toLocaleTimeString([], {hour:"2-digit",minute:"2-digit"}), late, row.check_out_at ? new Date(row.check_out_at).toLocaleTimeString([], {hour:"2-digit",minute:"2-digit"}) : "", Math.floor(breaks.tea / 60), Math.floor(breaks.washroom / 60), Math.floor(breaks.meal / 60), Math.floor(breaks.other / 60), Math.floor(breaks.total / 60), formatDuration(workedSeconds(row, clock))];
    })];
    const blob = new Blob(["\uFEFF" + rows.map(row => row.map(quote).join(",")).join("\r\n")], {type:"text/csv;charset=utf-8;"});
    const url = URL.createObjectURL(blob); const link = document.createElement("a"); link.href = url; link.download = `timehub-attendance-${month}.csv`; link.click(); URL.revokeObjectURL(url);
  };
  const ownRows = visibleRows.filter(row => row.user_id === user.id);
  const todayBreaks = ownAttendance ? breakTotals(ownAttendance, clock) : { tea: 0, washroom: 0, meal: 0, other: 0, total: 0 };

  return <section className="timehub-shell">
    <header className="timehub-hero"><div><span className="timehub-eyebrow"><Clock3 size={15}/> INDEPENDENT EMPLOYEE PORTAL</span><h2>TimeHub</h2><p>Attendance, breaks, and verified working hours in one private space.</p><div className="timehub-live-clock">{new Intl.DateTimeFormat("en-IN", { timeZone: "Asia/Kolkata", dateStyle: "full" }).format(new Date(clock))} · {new Intl.DateTimeFormat("en-IN", { timeZone: "Asia/Kolkata", hour: "2-digit", minute: "2-digit", second: "2-digit", hour12: true }).format(new Date(clock))} IST</div></div><label className="timehub-month">Report month<input type="month" value={month} onChange={event => setMonth(event.target.value)}/></label></header>
    <div className="timehub-metrics">
      <article><span>Today’s status</span><strong className={currentStatus === "Working" ? "is-working" : currentStatus.startsWith("On ") ? "is-break" : ""}>{currentStatus}</strong><small>{ownAttendance ? new Date(ownAttendance.check_in_at).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" }) : "No check-in yet"}</small></article>
      <article><span>Working today</span><strong>{ownAttendance ? formatDuration(workedSeconds(ownAttendance, clock)) : "0h 00m"}</strong><small>Breaks excluded automatically</small></article>
      <article><span>Break time today</span><strong>{formatDuration(todayBreaks.total)}</strong><small>Tea {formatDuration(todayBreaks.tea)} · Washroom {formatDuration(todayBreaks.washroom)} · Lunch/dinner {formatDuration(todayBreaks.meal)}</small></article>
      <article><span>Worked this month</span><strong>{formatDuration(monthlySeconds)}</strong><small>{visibleRows.length} authorized attendance records</small></article>
    </div>

    <div className="timehub-columns">
      <section className="panel timehub-clock-panel"><div className="panel-heading"><div><h3>Employee attendance</h3><p>Your personal attendance controls</p></div><span className="timehub-status"><i className={currentStatus === "Working" ? "active" : ""}/>{currentStatus}</span></div>
        {!canTrackOwn ? <div className="timehub-empty"><ShieldCheck size={22}/><b>TimeHub access is not assigned</b><span>An administrator must enable your personal attendance access.</span></div> : <div className="timehub-actions">
          {!ownAttendance ? <button className="primary-button" disabled={busy} onClick={() => void runAttendanceAction("timehub_check_in")}><LogIn size={17}/> Check in</button> : !ownAttendance.check_out_at ? ownAttendance.break_started_at
            ? <><button className="primary-button" disabled={busy} onClick={() => void runAttendanceAction("timehub_end_break")}><Check size={17}/> End {ownAttendance.break_type ? breakLabels[ownAttendance.break_type] : "uncategorized"} break</button><button className="secondary-button" disabled={busy} onClick={() => void runAttendanceAction("timehub_check_out")}><LogOut size={17}/> Check out</button></>
            : <><button className="secondary-button" disabled={busy} onClick={() => void runAttendanceAction("timehub_start_break", "tea")}><Coffee size={17}/> Tea break</button><button className="secondary-button" disabled={busy} onClick={() => void runAttendanceAction("timehub_start_break", "washroom")}><Bath size={17}/> Washroom break</button><button className="secondary-button" disabled={busy} onClick={() => void runAttendanceAction("timehub_start_break", "meal")}><Utensils size={17}/> Lunch / dinner break</button><button className="primary-button" disabled={busy} onClick={() => void runAttendanceAction("timehub_check_out")}><LogOut size={17}/> Check out</button></>
            : <div className="timehub-day-complete"><Check size={18}/> You completed today’s attendance session.</div>}
          {ownAttendance&&<p className="timehub-shift-note">Clocked in at {new Date(ownAttendance.check_in_at).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" })}{ownAttendance.check_out_at?` · Clocked out at ${new Date(ownAttendance.check_out_at).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" })}`:""}</p>}
        </div>}
      </section>
      <section className="panel timehub-month-panel"><div className="panel-heading"><div><h3>Monthly summary</h3><p>Visible only within your TimeHub permissions</p></div><Activity size={18}/></div><div className="timehub-summary-line"><span>Attendance days</span><b>{ownRows.length}</b></div><div className="timehub-summary-line"><span>Average working day</span><b>{ownRows.length ? formatDuration(ownRows.reduce((sum,row)=>sum+workedSeconds(row,clock),0)/ownRows.length) : "0h 00m"}</b></div><div className="timehub-summary-line"><span>Completed days</span><b>{ownRows.filter(row=>Boolean(row.check_out_at)).length}</b></div><small className="timehub-private-note"><ShieldCheck size={13}/> Attendance is scoped to explicit TimeHub grants.</small></section>
    </div>

    {(isAdmin || grant?.can_view_team || grant?.can_view_reports) && <section className="panel timehub-history-panel"><div className="panel-heading"><div><h3>{isAdmin ? "Organization attendance report" : grant?.can_view_reports ? "Authorized attendance report" : "Assigned team attendance"}</h3><p>{isAdmin ? "Full date-wise attendance for the selected month." : grant?.can_view_reports ? "Organization report access was explicitly granted to your account." : "Only employees assigned to your manager account appear here."}</p></div><div className="timehub-report-actions"><span><Users size={18}/></span><button className="secondary-button" onClick={exportAttendanceCsv}><Download size={15}/> Download CSV</button></div></div><div className="table-wrap"><table><thead><tr>{isAdmin&&<th>Manage</th>}<th>Employee</th><th>Date</th><th>Status</th><th>Shift</th><th>Check in</th><th>Late</th><th>Check out</th><th>Tea</th><th>Washroom</th><th>Lunch / dinner</th><th>Other</th><th>Total breaks</th><th>Actual hours</th></tr></thead><tbody>{visibleRows.map(row=>{const member=members.find(item=>item.id===row.user_id);return <tr key={row.id}>{isAdmin&&<td><button className="danger-button" title="Delete attendance report" onClick={()=>void deleteAttendance(row)}><Trash2 size={14}/> Delete report</button></td>}<td>{row.employee_name||member?.full_name||row.employee_email||member?.email||"Former employee"}</td><td>{new Date(`${row.attendance_date}T12:00:00`).toLocaleDateString()}</td><td>{row.check_out_at?"Complete":row.break_started_at?"On break":"Working"}</td><td>{row.scheduled_check_in_at?new Date(row.scheduled_check_in_at).toLocaleTimeString([], {hour:"2-digit",minute:"2-digit"}):"—"}</td><td>{new Date(row.check_in_at).toLocaleTimeString([], {hour:"2-digit",minute:"2-digit"})}</td><td>{row.scheduled_check_in_at?`${Math.max(0,Math.floor((new Date(row.check_in_at).getTime()-new Date(row.scheduled_check_in_at).getTime()-Number(row.shift_grace_minutes||0)*60000)/60000))} min`:"—"}</td><td>{row.check_out_at?new Date(row.check_out_at).toLocaleTimeString([], {hour:"2-digit",minute:"2-digit"}):"—"}</td><td>{formatDuration(breakTotals(row,clock).tea)}</td><td>{formatDuration(breakTotals(row,clock).washroom)}</td><td>{formatDuration(breakTotals(row,clock).meal)}</td><td>{formatDuration(breakTotals(row,clock).other)}</td><td>{formatDuration(breakTotals(row,clock).total)}</td><td><b>{formatDuration(workedSeconds(row,clock))}</b></td></tr>})}{!visibleRows.length&&<tr><td colSpan={isAdmin?10:9}>No authorized attendance records for this month.</td></tr>}</tbody></table></div></section>}

    {canManageAccess && <section className="panel timehub-admin-panel"><div className="panel-heading"><div><h3>TimeHub access management</h3><p>Grant personal, assigned-team, and overall report access separately.</p></div><ShieldCheck size={18}/></div><div className="timehub-permission-legend"><span><b>Personal</b> lets the employee use their clock and view their own history.</span><span><b>Team</b> shows only employees explicitly assigned below.</span><span><b>Reports</b> grants organization-wide attendance reports.</span></div><div className="table-wrap"><table><thead><tr><th>Employee</th><th>Personal access</th><th>Team attendance</th><th>Overall reports</th><th>Assigned employees</th><th>Shift start</th><th>Shift end</th><th>Grace (min)</th></tr></thead><tbody>{members.filter(member=>member.is_active).map(member=>{const saved=grants.find(item=>item.user_id===member.id);const assigned=teamGrants.filter(item=>item.manager_user_id===member.id);return <tr key={member.id}><td><b>{member.full_name||member.email.split("@")[0]}</b><small className="timehub-member-email">{member.email}</small></td><td><input type="checkbox" aria-label={`Personal TimeHub access for ${member.email}`} checked={Boolean(saved?.can_access)} onChange={event=>void changeGrant(member.id,{can_access:event.target.checked})}/></td><td><input type="checkbox" aria-label={`Team attendance access for ${member.email}`} checked={Boolean(saved?.can_view_team)} onChange={event=>void changeGrant(member.id,{can_view_team:event.target.checked})}/></td><td>{isAdmin?<input type="checkbox" aria-label={`Overall attendance report access for ${member.email}`} checked={Boolean(saved?.can_view_reports)} onChange={event=>void changeGrant(member.id,{can_view_reports:event.target.checked})}/>:<small>Admin controlled</small>}</td><td>{(isAdmin||member.id===user.id)&&<div className="timehub-team-editor"><select aria-label={`Choose employee for ${member.email}`} value={employeeChoice[member.id]??""} onChange={event=>setEmployeeChoice(current=>({...current,[member.id]:event.target.value}))}><option value="">Choose employee</option>{members.filter(person=>person.is_active&&person.id!==member.id&&!assigned.some(item=>item.employee_user_id===person.id)).map(person=><option value={person.id} key={person.id}>{person.full_name||person.email}</option>)}</select><button type="button" className="secondary-button" disabled={!employeeChoice[member.id]} onClick={()=>void addTeamMember(member.id)}>Assign</button></div>}<div className="timehub-team-chips">{assigned.map(item=><span key={item.employee_user_id}>{members.find(person=>person.id===item.employee_user_id)?.full_name||members.find(person=>person.id===item.employee_user_id)?.email||"Employee"}<button type="button" aria-label={`Remove assigned employee from ${member.email}`} onClick={()=>void removeTeamMember(item)}>×</button></span>)}</div></td><td><input aria-label={`Shift start for ${member.email}`} type="time" value={saved?.shift_start_time?.slice(0,5)??"09:00"} onChange={event=>void changeGrant(member.id,{shift_start_time:event.target.value})}/></td><td><input aria-label={`Shift end for ${member.email}`} type="time" value={saved?.shift_end_time?.slice(0,5)??"18:00"} onChange={event=>void changeGrant(member.id,{shift_end_time:event.target.value})}/></td><td><input aria-label={`Grace minutes for ${member.email}`} type="number" min="0" max="240" value={saved?.shift_grace_minutes??0} onChange={event=>void changeGrant(member.id,{shift_grace_minutes:Number(event.target.value)})}/></td></tr>})}{!members.length&&<tr><td colSpan={5}>No active company accounts are registered.</td></tr>}</tbody></table></div></section>}

    <footer className="timehub-footer"><CalendarDays size={14}/> Times are recorded by the secure database clock and displayed in India Standard Time.</footer>
  </section>;
}


