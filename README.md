# Lab 41 — Troubleshoot a service that won't start

A business application is down because its database service won't start. The service is real (Microsoft SQL Server Express), and so are the causes: a Group Policy that removed a user right, and a password rotation that only got halfway.

You deploy a small Active Directory environment in your own Azure subscription: a domain controller, **DC01**, and a member server, **APP01**. A script breaks something in one of 2 ways. Each break comes with a ticket. You investigate with the same tools admins use at work, fix the cause, and run a verifier that reports `PASS` or `FAIL`.

## What you'll learn

- **Services log on as an account.** SQL Server here runs as the domain account `CORP\svc_sql`. If that logon fails, the service can't start: **error 1069**, "The service did not start due to a logon failure."
- **The System log tells you why.** Service Control Manager **event 7041** means the account lacks a logon right, such as **Log on as a service**. **Event 7038** means a bad password, or a disabled or locked account.
- **GPO user rights replace local settings.** When a GPO defines a user right, it replaces the computer's whole local list for that right. A local fix in `secpol.msc` gets overwritten at the next policy refresh. The fix belongs in the GPO.

Microsoft's reference: [Error 1069 when you start SQL Server](https://learn.microsoft.com/troubleshoot/sql/database-engine/startup-shutdown/error-1069-service-cannot-start).

## The environment

```text
corp.example.test
└── Corp
    ├── Servers            ← APP01, running SQL Server Express (SQLEXPRESS). "Corp Server Rights" is linked here.
    └── Service Accounts   ← svc_sql
```

**Corp Server Rights** defines **Log on as a service** for servers: `NT SERVICE\ALL SERVICES` (built-in service accounts) and `CORP\svc_sql`. When everything works, the **SQL Server (SQLEXPRESS)** service runs on APP01 as `CORP\svc_sql`.

## 1. Deploy the lab

You need:

- An Azure subscription where you can create a resource group, two Windows VMs, networking, and VM Run Commands
- [Terraform](https://developer.hashicorp.com/terraform/install) 1.7 or later and the [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli)
- A Remote Desktop client
- Your current public IPv4 address (search "what is my IP")

Run these commands locally from the repository root:

```sh
az login
terraform init
terraform apply
```

Enter your Azure subscription ID and your public IPv4 address with `/32` on the end, for example `203.0.113.42/32`. Review the plan and approve it.

Terraform creates both VMs, promotes DC01 to a new forest, joins APP01 to the domain, and installs SQL Server Express on APP01 from Microsoft's download, running as `CORP\svc_sql`. Each VM restarts once on its own. **The whole apply takes about 45–60 minutes.** Azure charges apply while the lab exists.

When it finishes, get your connection details:

```sh
terraform output -raw dc_rdp_address
terraform output -raw app01_rdp_address
terraform output -raw domain_admin_password
```

Run the password command in a private terminal. Terraform state holds the generated passwords, so keep state, plans, and passwords private until teardown is complete.

## 2. Connect

Use Remote Desktop to connect to both servers as `CORP\Administrator` with the domain admin password:

- **DC01** is where you run the lab script and make most changes.
- **APP01** is the server where users hit the problem.

Work mostly on APP01: that's where the service runs and where its errors are logged.

## 3. Work a ticket

On DC01, open **Windows PowerShell as Administrator** and start a scenario:

```powershell
C:\Lab\Invoke-Lab.ps1 -Action Break -Scenario 1
```

The script breaks the environment and prints the ticket. Then:

1. Reproduce the symptom.
2. Collect evidence (see the tools below).
3. Find the cause and fix it.
4. Check your fix:

   ```powershell
   C:\Lab\Invoke-Lab.ps1 -Action Verify
   ```

Verify forces a policy refresh on APP01, restarts SQL Server, and checks that it runs as svc_sql. It also checks that Corp Server Rights is still linked and still defines the right. A fix that works only by breaking something else fails.

Work through scenarios 1 to 2. Each `Break` starts from a clean, healthy state.

| Scenario | Ticket |
|---|---|
| 1 | The accounting database is down after a user rights "standardization" |
| 2 | The database didn't come back after a password rotation |

Stuck? The answers and explanations are in [SOLUTIONS.md](SOLUTIONS.md). Try each ticket on your own first.

### Tools to use

On **APP01**:

| Where | What to look for |
|---|---|
| **Services** (`services.msc`) › SQL Server (SQLEXPRESS) | Its status, and the **Log On** tab |
| Event Viewer › Windows Logs › **System**, source **Service Control Manager** | Events **7000**, **7038**, **7041**, and the reason they give |
| `gpresult /h C:\gp.html` | Which GPO sets **Log on as a service**, under Security Settings › Local Policies › User Rights Assignment |
| `secpol.msc` › Local Policies › User Rights Assignment | The rights in effect. Settings defined by a GPO are greyed out |

On **DC01**, in **Group Policy Management**, edit **Corp Server Rights**: Computer Configuration › Policies › Windows Settings › Security Settings › Local Policies › User Rights Assignment. Manage svc_sql in Active Directory Users and Computers.

### Start over

If you get lost or break something else, restore the healthy state:

```powershell
C:\Lab\Invoke-Lab.ps1 -Action Reset
```

## 4. Tear down

From your local repository, record the resource group name, then destroy everything. Enter the same values you used to deploy.

```sh
terraform output -raw resource_group_name
terraform destroy
az group exists --name YOUR_LAB_RESOURCE_GROUP --subscription YOUR_SUBSCRIPTION_ID
```

The last command should print `false`. After teardown, delete local state backups, saved plans, and any copies of the passwords.

## Troubleshooting the lab itself

- **Apply fails at a Run Command step** (`initialize-forest`, `join-domain`, `create-service-account`, `install-sql`, or `initialize-lab`). Read that step's output in the Azure portal: open the VM, then **Operations → Run command**. From the command line: `az vm run-command show --resource-group YOUR_LAB_RESOURCE_GROUP --vm-name lab41-dc --name initialize-lab --expand instanceView`. Steps on APP01 use `--vm-name lab41-app01`. Run `terraform apply` again to retry; finished steps are skipped.
- **`install-sql` fails.** APP01 downloads SQL Server Express from Microsoft through its public IP. The step retries each stage on its own and only succeeds once SQL Server is running and answers a query. If it still fails, read the step's output or `C:\SQLMedia-install.log` on APP01, then run `terraform apply` again; the script picks up where it left off.
- **RDP times out.** Make sure both VMs are running and that your public IP still matches the `/32` you entered. If it changed, run `terraform apply` with the new address.
- **You can't log on to APP01 with a domain account.** Log on as `.\labbootstrap` with `terraform output -raw bootstrap_password`, then check that APP01 can reach DC01.
- **Verify says it can't reach APP01.** Wait for APP01 to finish any restart and try again.
- **Terraform reports a VM size restriction.** Pick a size or region your subscription allows: `-var 'vm_size=YOUR_SIZE'`, `-var 'member_vm_size=YOUR_SIZE'`, or `-var 'location=YOUR_REGION'`. Use the same values at teardown.

## Safety notes

- Inbound RDP is allowed only from the single IP address you enter. Everything else from the internet is denied. No scenario changes the network rules or Remote Desktop.
- Each VM reaches the internet outbound through its own public IP (for Windows Update and activation). Nothing from the internet can start a connection to the VMs except RDP from your IP. APP01 uses it to download SQL Server Express.
- All names, accounts, passwords, and the `corp.example.test` domain are fictional. Test account passwords the lab prints are for this lab only.

To check the Terraform configuration locally, run `terraform fmt -check -recursive`, `terraform validate`, and `terraform test` after `terraform init`.

## License

[MIT](LICENSE)
