# Lab 41 solutions

**Spoilers.** Try each ticket first. The point is the investigation, not the answer.

---

## Scenario 1 — GPO removed "Log on as a service"

**Cause:** Corp Server Rights was "standardized" to grant **Log on as a service** only to `NT SERVICE\ALL SERVICES`. When a GPO defines a user right, it replaces the computer's whole local list, so `CORP\svc_sql` lost the right and SQL Server can't log on.

**Evidence:**

- Starting the service fails with **error 1069**.
- The System log has Service Control Manager **event 7041**: the account hasn't been granted the requested logon type.
- `gpresult /h` shows Corp Server Rights as the winning GPO for Log on as a service. In `secpol.msc` the setting is greyed out because a GPO defines it.

**Fix:** Edit **Corp Server Rights** › User Rights Assignment › **Log on as a service** and add `CORP\svc_sql` next to `NT SERVICE\ALL SERVICES`. Run `gpupdate /force` on APP01, then start the service.

**Trap:** Adding svc_sql in `secpol.msc` on APP01 works until the next policy refresh, then the GPO removes it again. Making svc_sql a local administrator, or running SQL Server as LocalSystem, hides the problem and weakens the server. Verify fails all three.

---

## Scenario 2 — Password changed in AD, not in the service

**Cause:** svc_sql's password was rotated in AD, but the SQL Server service still has the old password saved.

**Evidence:** Error 1069 again, but the System log has **event 7038**: the user name or password is incorrect.

**Fix:** Reset svc_sql's password to a value you know, then update the service: **SQL Server Configuration Manager** › SQL Server Services › SQL Server (SQLEXPRESS) › Properties › Log On, or the **Log On** tab in `services.msc`. Start the service.

**Rule:** Every place that stores a service account's password must be updated when it rotates. Group managed service accounts (gMSAs) avoid this, because Windows rotates the password for you.
