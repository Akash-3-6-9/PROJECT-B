# Written questions

Short, practical answers are best. Bullet points are fine. Aim for ~30 minutes total.

*All domain names and IP addresses below are illustrative placeholders.*

## 1. Least-privilege S3 access

> Our backup job should be able to **upload new files to `s3://bsf-backups/site-x/`** and nothing else: no reading or deleting other backups, no access to other buckets.
> 
> a) Write the IAM policy (JSON) you'd attach.
> b) The job runs on an EC2 instance / VPS. How should it get credentials? Why is that better than an access key in a script?

### a) IAM policy

I would attach a policy like this to the IAM role used by the backup job:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "s3:PutObject",
        "s3:AbortMultipartUpload"
      ],
      "Resource": "arn:aws:s3:::bsf-backups/site-x/*"
    }
  ]
}
```

This allows the job to upload objects only under the `site-x/` prefix. It does not grant permission to read, list, or delete objects, or access other buckets.

I would keep the bucket already created and handle bucket-level settings, such as Block Public Access, separately.

### b) Credentials

For an EC2 server, I would attach an IAM role (instance profile) to the instance and let the AWS CLI or SDK obtain temporary credentials through the instance metadata service (IMDSv2).

I would not store AWS access keys in the backup script because long-lived credentials could be exposed through the script, Git, shell history, or a server compromise.

For a non-AWS VPS, I would use IAM Roles Anywhere or short-lived STS credentials rather than storing permanent access keys.

## 2. Cloudflare Error 525

> A customer moved their WordPress site to one of our servers. DNS is on Cloudflare (proxied, orange cloud). Since the move, visitors see **Error 525: SSL handshake failed**.
> 
> List what you'd check, in order, and what each check tells you.

A 525 error means Cloudflare could not complete the TLS handshake with the origin server. I would troubleshoot it from Cloudflare towards the origin:

1. **DNS** – Confirm the domain points to the correct origin IP and the Cloudflare proxy is enabled.

   ```bash
   dig +short example.com
   ```

   This normally returns Cloudflare IP addresses when the proxy is enabled. I would separately verify that the Cloudflare DNS record points to the correct origin IP.

2. **Cloudflare SSL/TLS mode** – Check whether Cloudflare is using **Full** or **Full (strict)** and confirm the origin configuration is compatible with that mode.

3. **Port 443** – Check that the origin is listening on HTTPS and that port 443 is allowed through the firewall or security group.

   ```bash
   sudo ss -lntp | grep :443
   ```

4. **Test the TLS handshake directly** – Test the origin while specifying the hostname/SNI.

   ```bash
   openssl s_client -connect ORIGIN_IP:443 -servername example.com -brief
   ```

   This helps identify TLS listener, SNI, certificate, or protocol negotiation problems.

5. **Certificate and SNI** – Verify that the correct certificate is returned for `example.com`. After a migration, the wrong virtual host or certificate can cause problems.

   ```bash
   openssl s_client -connect ORIGIN_IP:443 -servername example.com 2>/dev/null | openssl x509 -noout -subject -issuer -dates
   ```

6. **Certificate validity** – Check the certificate expiry, hostname, and certificate chain. With **Full (strict)**, Cloudflare validates the origin certificate, so it must be valid, match the hostname, and be trusted by Cloudflare.

7. **TLS configuration** – Check the origin's supported TLS versions and cipher configuration to ensure they are compatible with Cloudflare.

8. **Firewall and security controls** – Check AWS Security Groups/NACLs, iptables/firewalld, fail2ban, and ModSecurity. Make sure port 443 allows connections from Cloudflare's published IP ranges. If Authenticated Origin Pulls is enabled, the origin must also be configured to expect Cloudflare's client certificate.

9. **Logs and final reproduction** – Check the relevant Nginx/Apache SSL and error logs while reproducing the issue.

   ```bash
   sudo tail -f /var/log/nginx/error.log
   sudo tail -f /usr/local/apache/logs/error_log
   ```

   I would also test the origin directly while preserving the hostname and SNI:

   ```bash
   curl -vk --resolve example.com:443:ORIGIN_IP https://example.com
   ```

Once the origin TLS configuration is fixed, I would use **Full (strict)** rather than a less secure SSL mode.

## 3. Emails landing in spam

> A customer's WooCommerce order emails are sent through **Amazon SES** and are landing in spam for Gmail users.
> 
> Which DNS records and SES settings would you check, and what should each look like?

I would first check the DNS authentication records, then verify the Amazon SES configuration and test an actual email.

1. **SPF** – Check whether Amazon SES and any other legitimate email services are authorized to send emails for the domain.

   ```bash
   dig TXT example.com
   ```

   Example:

   ```text
   v=spf1 include:amazonses.com ~all
   ```

   Ensure there is only one SPF record and that it includes all legitimate sending services. The exact record depends on the sending setup.

2. **DKIM** – Check whether Easy DKIM is enabled in Amazon SES under Verified Identities. SES provides three CNAME records that must be added to DNS. Verify that all three records resolve and SES reports DKIM as successful.

3. **DMARC** – Check whether a DMARC TXT record exists.

   ```bash
   dig TXT _dmarc.example.com
   ```

   Example:

   ```text
   v=DMARC1; p=none; rua=mailto:dmarc@example.com
   ```

   This enables authentication reporting. Start with monitoring and move to quarantine or reject after verifying legitimate email sources. Ensure SPF or DKIM passes with domain alignment.

4. **Custom MAIL FROM domain** – Check whether SES has a custom MAIL FROM domain configured, for example `bounce.example.com`.

   ```bash
   dig MX bounce.example.com
   dig TXT bounce.example.com
   ```

   If configured, verify that its MX record points to `feedback-smtp.<region>.amazonses.com` and its SPF TXT record authorizes SES.

   Without a custom MAIL FROM domain, SES uses its default MAIL FROM domain. SPF can still pass, but it generally won't align with the visible From domain for DMARC. In that case, DMARC can pass through aligned DKIM.

5. **SES configuration** – Confirm the sending domain is verified, DKIM is successful, the account has production access rather than sandbox restrictions, and WooCommerce is using the correct SES region and SMTP configuration.

6. **Bounce and complaint rates** – Check SES bounce and complaint metrics, suppression lists, and sending reputation. High bounce or complaint rates can negatively affect email deliverability.

7. **Email content and testing** – Check that the From address uses the customer's domain, links are valid, and emails contain both HTML and plain-text versions. Send a test WooCommerce order email to Gmail and use Gmail's Show Original option to verify:

   ```text
   SPF: PASS
   DKIM: PASS
   DMARC: PASS
   ```

My priority would be to get SPF, DKIM, and DMARC correctly configured with proper domain alignment. If authentication passes but emails still land in spam, I would investigate SES reputation, recipient engagement, and email content.

## 4. cPanel server at 100% CPU

> A shared cPanel/WHM server hosting 40 customer WordPress sites is at 100% CPU. Sites are slow. You have root SSH.
> 
> What do you do in your **first 10 minutes**? Be specific about commands/tools and what you're looking for.

My first priority would be to identify what is consuming CPU and whether the issue is caused by a particular website, heavy traffic, PHP processes, or MySQL.

1. **Check server health** – Check the load average, CPU cores, and overall resource usage.

   ```bash
   uptime
   nproc
   top -c
   vmstat 1 5
   ```

   Check whether the load is high compared to the number of CPU cores and identify processes consuming the most CPU. `vmstat` helps identify CPU usage, I/O wait, and swapping.

2. **Identify the affected account** – Find the processes using the most CPU and check which cPanel user owns them.

   ```bash
   ps -eo pid,user,pcpu,etime,cmd --sort=-pcpu | head -15
   ```

   If CloudLinux is installed, I would also check `lveinfo` to identify accounts hitting their resource limits.

3. **Check website traffic** – Inspect Apache domain logs to identify unusual traffic or repeated requests.

   ```bash
   tail -100 /usr/local/apache/domlogs/example.com
   ```

   To identify the IP addresses generating the most requests:

   ```bash
   awk '{print $1}' /usr/local/apache/domlogs/example.com | sort | uniq -c | sort -rn | head
   ```

   Look for repeated requests from the same IP, excessive requests to `wp-login.php`, `xmlrpc.php`, or other resource-heavy URLs.

4. **Check PHP and background processes** – Look for stuck PHP processes, suspicious processes, unexpected cron jobs, or backup tasks running at the same time.

   ```bash
   crontab -l -u username
   ```

   I would correlate cron schedules with the time CPU usage increased and investigate suspicious processes.

5. **Check MySQL** – Look for long-running queries and database activity.

   ```bash
   mysqladmin proc stat
   ```

   This shows the MySQL process list and server status. On a typical cPanel setup, root database credentials are configured in `/root/.my.cnf`.

6. **Mitigate the issue** – If one account is causing the high CPU usage, I would first try to limit its resource usage or block abusive traffic. If necessary, temporarily suspend the affected account according to the incident procedure. For runaway processes, I would try a normal `kill` before using `kill -9`.

   I would avoid restarting Apache, PHP-FPM, or the entire server without identifying the cause first.

After the immediate issue is resolved, I would investigate the root cause, review application and database logs, and configure per-account resource limits and monitoring to prevent recurrence.
