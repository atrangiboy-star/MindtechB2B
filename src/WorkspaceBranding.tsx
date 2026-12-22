import { useEffect, useState } from "react";
import type { SupabaseClient, User } from "@supabase/supabase-js";
import { Building2, ImagePlus, RotateCcw, ShieldCheck } from "lucide-react";

type Department = { id: string; name: string };
type Props = {
  supabase: SupabaseClient | null;
  user: User;
  companyLogo: string;
  onCompanyLogoChange: (logo: string) => void;
  onDepartmentLogoChange: (department: string, logo: string | null) => void;
  notify: (message: string) => void;
};

async function resizeLogo(file: File) {
  if (!file.type.startsWith("image/")) throw new Error("Choose an image file.");
  if (file.size > 10 * 1024 * 1024) throw new Error("Choose an image under 10 MB.");
  const bitmap = await createImageBitmap(file);
  const scale = Math.min(1, 720 / bitmap.width, 340 / bitmap.height);
  const canvas = document.createElement("canvas");
  canvas.width = Math.max(1, Math.round(bitmap.width * scale));
  canvas.height = Math.max(1, Math.round(bitmap.height * scale));
  const context = canvas.getContext("2d");
  if (!context) { bitmap.close(); throw new Error("Could not prepare that image."); }
  context.clearRect(0, 0, canvas.width, canvas.height);
  context.drawImage(bitmap, 0, 0, canvas.width, canvas.height);
  bitmap.close();
  const image = canvas.toDataURL("image/webp", 0.88);
  if (image.length > 3_000_000) throw new Error("This logo is still too large. Choose a smaller image.");
  return image;
}

export default function WorkspaceBranding({ supabase, user, companyLogo, onCompanyLogoChange, onDepartmentLogoChange, notify }: Props) {
  const [departmentRows, setDepartmentRows] = useState<Department[]>([]);
  const [departmentLogos, setDepartmentLogos] = useState<Record<string, string>>({});
  const [saving, setSaving] = useState("");

  useEffect(() => {
    if (!supabase) return;
    let active = true;
    Promise.all([
      supabase.from("departments").select("id,name").eq("is_active", true).order("name"),
      supabase.from("department_branding").select("department_id,logo_data_url"),
    ]).then(([departmentResult, logoResult]) => {
      if (!active) return;
      const rows = (departmentResult.data ?? []) as Department[];
      setDepartmentRows(rows);
      if (logoResult.error) { notify("Department logos could not be loaded: " + logoResult.error.message); return; }
      const byId = new Map((logoResult.data ?? []).map((row: any) => [String(row.department_id), String(row.logo_data_url)]));
      const byName = Object.fromEntries(rows.flatMap(row => byId.has(row.id) ? [[row.name, byId.get(row.id)!]] : []));
      setDepartmentLogos(byName);
      Object.entries(byName).forEach(([name, logo]) => onDepartmentLogoChange(name, logo));
      if (departmentResult.error) notify("Department list could not be loaded: " + departmentResult.error.message);
    });
    return () => { active = false; };
  }, [supabase, onDepartmentLogoChange, notify]);

  const saveCompanyLogo = async (file?: File) => {
    if (!file || !supabase) return;
    setSaving("company");
    try {
      const logo_data_url = await resizeLogo(file);
      const { error } = await supabase.from("company_branding").upsert({ id: "default", logo_data_url, updated_by: user.id, updated_at: new Date().toISOString() }, { onConflict: "id" });
      if (error) throw error;
      onCompanyLogoChange(logo_data_url);
      notify("Company logo updated across the workspace.");
    } catch (error) { notify("Company logo was not saved: " + (error as Error).message); }
    finally { setSaving(""); }
  };

  const saveDepartmentLogo = async (department: Department, file?: File) => {
    if (!file || !supabase) return;
    setSaving(department.id);
    try {
      const logo_data_url = await resizeLogo(file);
      const { error } = await supabase.from("department_branding").upsert({ department_id: department.id, logo_data_url, updated_by: user.id, updated_at: new Date().toISOString() }, { onConflict: "department_id" });
      if (error) throw error;
      setDepartmentLogos(current => ({ ...current, [department.name]: logo_data_url }));
      onDepartmentLogoChange(department.name, logo_data_url);
      notify(department.name + " logo updated.");
    } catch (error) { notify("Department logo was not saved: " + (error as Error).message); }
    finally { setSaving(""); }
  };

  const removeCompanyLogo = async () => {
    if (!supabase || !window.confirm("Restore the default company logo across the workspace?")) return;
    setSaving("company");
    const { error } = await supabase.from("company_branding").update({ logo_data_url: null, updated_by: user.id, updated_at: new Date().toISOString() }).eq("id", "default");
    setSaving("");
    if (error) return notify("Company logo was not reset: " + error.message);
    onCompanyLogoChange("");
    notify("Default company logo restored.");
  };

  const removeDepartmentLogo = async (department: Department) => {
    if (!supabase || !window.confirm(`Remove the ${department.name} logo?`)) return;
    setSaving(department.id);
    const { error } = await supabase.from("department_branding").delete().eq("department_id", department.id);
    setSaving("");
    if (error) return notify("Department logo was not removed: " + error.message);
    setDepartmentLogos(current => { const next = { ...current }; delete next[department.name]; return next; });
    onDepartmentLogoChange(department.name, null);
    notify(department.name + " logo removed.");
  };

  return <section id="settings-branding" className="panel branding-panel">
    <div className="panel-heading branding-heading"><div><span className="branding-kicker"><ShieldCheck size={14}/> SUPER ADMIN</span><h2>Branding & identity</h2><p>Set the logos people see across sign in, the workspace, and department views.</p></div><Building2 size={20}/></div>
    <article className="company-branding-card">
      <div className="branding-card-copy"><span className="branding-icon"><Building2 size={18}/></span><div><h3>Company logo</h3><p>Used on the sign-in page and throughout the workflow.</p></div></div>
      <div className="branding-card-actions"><div className="branding-preview company-logo-preview">{companyLogo ? <img src={companyLogo} alt="Current company logo"/> : <img src="./mindtechb2b-logo.svg" alt="Default company logo"/>}</div><label className="branding-upload-button"><ImagePlus size={15}/>{saving === "company" ? "Saving…" : "Change logo"}<input type="file" accept="image/*" disabled={saving === "company"} onChange={event => { const file = event.target.files?.[0]; event.target.value = ""; void saveCompanyLogo(file); }}/></label>{companyLogo&&<button className="secondary-button" disabled={saving === "company"} onClick={()=>void removeCompanyLogo()}><RotateCcw size={14}/> Restore default</button>}</div>
    </article>
    <div className="branding-departments-heading"><div><h3>Department logos</h3><p>Each logo appears when that department is selected.</p></div><span>{departmentRows.length} departments</span></div>
    <div className="branding-department-grid">{departmentRows.map(department=><article className="branding-department-card" key={department.id}><div className="branding-preview department-logo-preview">{departmentLogos[department.name]?<img src={departmentLogos[department.name]} alt={department.name+" logo"}/>:<Building2 size={22}/>}</div><div className="branding-department-copy"><b>{department.name}</b><small>{departmentLogos[department.name]?"Custom logo active":"Using company identity"}</small></div><label className="branding-upload-button compact"><ImagePlus size={14}/>{saving===department.id?"Saving…":"Upload logo"}<input type="file" accept="image/*" disabled={saving===department.id} onChange={event=>{const file=event.target.files?.[0];event.target.value="";void saveDepartmentLogo(department,file);}}/></label>{departmentLogos[department.name]&&<button className="text-button" disabled={saving===department.id} onClick={()=>void removeDepartmentLogo(department)}>Remove</button>}</article>)}</div>
    {!departmentRows.length&&<div className="branding-empty">No active departments are available yet.</div>}
    <small className="branding-security"><ShieldCheck size={13}/> Only Super Admins can change company or department branding.</small>
  </section>;
}
