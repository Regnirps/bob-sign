> **bob-sign: BOB Pro's fork of DocuSeal.**
> This repository is a modified version of [DocuSeal](https://github.com/docusealco/docuseal), based on DocuSeal tag `3.4.4`. The code BOB Pro runs is on the default branch, `bob/main`.
> It is distributed under the GNU Affero General Public License v3 together with DocuSeal's Section 7(b) Additional Terms; see [LICENSE](LICENSE) and [LICENSE_ADDITIONAL_TERMS](LICENSE_ADDITIONAL_TERMS), which are unchanged.
> Our changes are small and mostly branding: the BOB Pro name, Brad's logo files (`public/bob-logo.svg`, `public/bob-bug.svg`) and images made from them, and colours; a logo header and a thin footer rule in emails; clearer audit-log wording (no "Verify" link, a note explaining the SHA256 values, or, when documents and the audit log are combined into one file, a note that the values are for the individual signed documents, and a "Signed:" time for each signer); "there" in emails when `{submitter.first_name}` is blank or its first word contains "@" or "," (an email address as the name, or "Smith, Jane"; the name is stripped first, and filenames and other uses keep the plain first name); in the signed-copy email, `{submitter.first_name}` reads "there" when one email goes to several signers, and otherwise the recipient's own first name (not the last signer's); and an optional job-failure alert: when the `BOB_ALERT_EMAIL` environment variable is set, a background job that dies, or whose `retry_count` reaches 3, sends one plain-text email per job class per hour to that address, naming only the job class, queue, error class and submission/submitter id, plus two UTC times (when the job first failed, from Sidekiq's `failed_at`, and when the alert was queued, so a late alert can be recognized, and two emails with the same job class and the same alert-queued time, when it is not "unknown", are one alert sent twice) (`lib/bob_job_alert.rb`). The failing job's Sidekiq handlers only take that hour's claim and queue a separate alert job (`app/jobs/bob_job_alert_job.rb`, on its own `bob_alerts` queue, with `retry: false`), which sends the email, so a slow mail server never holds the failing job; the alert job reads `BOB_ALERT_EMAIL` when it runs and drops the alert if it is unset by then; it is at-least-once, so a shutdown while it waits on the mail server can deliver the same alert twice (only to that address); and if the alert job cannot be queued, the claim is given back. It uses the same mail path as every other email, so an outage of the app's own SMTP (or bad SMTP settings) cannot be reported by it and a failed alert leaves only a log line; with no SMTP configured the alert is dropped silently; and a failed alert still uses up that job class's hour, on purpose: otherwise every later failure of that class during an outage would queue another alert job that also waits on SMTP timeouts, filling the alert queue. For sign-in, when an account has Force 2FA on, a person without an authenticator code must set one up before using any signed-in page, each sign-in lasts 14 days (`SESSION_REMEMBER_DAYS` can set 1 to 14), and new or changed passwords need at least 12 characters. There are two roles, Admin and Member: a Member sees and changes only the documents they sent and the templates they made, plus templates an Admin has shared with the team (which they can send from and copy), and cannot open account settings, other users or permanent delete; an account always keeps an active Admin; self-signed and resubmitted documents record whose they are; and a hidden-copy (BCC) address belonging to someone who is not an Admin gets no copies of other people's documents. An optional monthly copy, off unless its five `BOB_BACKUP_*` environment variables are set, sends the database and every stored file, encrypted to a public key with the `age` program, to an Amazon S3 bucket that locks new objects for at least a year; it only works with Postgres and files on the local disk, the app cannot open a copy, and it emails `BOB_ALERT_EMAIL` when a copy is made, when a month's tries keep failing, when no copy has succeeded for 35 days, and when its settings are incomplete (`lib/bob_backup.rb`; the image adds `pg_dump` and `age`). The commit history on `bob/main` has the full detail. As the additional terms require, the "Powered by DocuSeal" attribution stays in the interactive user interface, next to a "Source code" link to this repository.
> DocuSeal is a trademark of its owners; this fork is not affiliated with or endorsed by DocuSeal.

<h1 align="center" style="border-bottom: none">
  <div>
    <a href="https://www.docuseal.com">
      <img  alt="DocuSeal" src="https://github.com/user-attachments/assets/38b45682-ffa4-4919-abde-d2d422325c44" width="80" />
      <br>
    </a>
    DocuSeal
  </div>
</h1>
<h3 align="center">
  Open source document filling and signing
</h3>
<p align="center">
  <a href="https://hub.docker.com/r/docuseal/docuseal">
    <img alt="Docker releases" src="https://img.shields.io/docker/v/docuseal/docuseal">
  </a>
  <a href="https://discord.gg/qygYCDGck9">
    <img src="https://img.shields.io/discord/1125112641170448454?logo=discord"/>
  </a>
  <a href="https://twitter.com/intent/follow?screen_name=docusealco">
    <img src="https://img.shields.io/twitter/follow/docusealco?style=social" alt="Follow @docusealco" />
  </a>
</p>
<p>
DocuSeal is an open source platform that provides secure and efficient digital document signing and processing. Create PDF forms to have them filled and signed online on any device with an easy-to-use, mobile-optimized web tool.
</p>
<h2 align="center">
  <a href="https://demo.docuseal.tech">✨ Live Demo</a>
  <span>|</span>
  <a href="https://docuseal.com/sign_up">☁️ Try in Cloud</a>
</h2>

[![Demo](https://github.com/user-attachments/assets/8344a341-96cf-4df3-aaae-5458a21a65b3)](https://demo.docuseal.tech)

## Features
- PDF form fields builder (WYSIWYG)
- 12 field types available (Signature, Date, File, Checkbox etc.)
- Multiple submitters per document
- Automated emails via SMTP
- Files storage on disk or AWS S3, Google Storage, Azure Cloud
- Automatic PDF eSignature
- PDF signature verification
- User management
- Mobile-optimized signing
- 7 UI languages with signing available in 14 languages
- API and Webhooks for integrations
- Easy to deploy in minutes
- Mobile apps for [iOS](https://apps.apple.com/us/app/docuseal-e-signature/id6823564236) and [Android](https://play.google.com/store/apps/details?id=com.docuseal.app)

## Pro Features
- Company logo and white-label
- User roles
- Automated reminders
- Invitation and identity verification via SMS
- Conditional fields and formulas
- Bulk send with CSV, XLSX spreadsheet import
- SSO / SAML
- Template creation with HTML API ([Guide](https://www.docuseal.com/guides/create-pdf-document-fillable-form-with-html-api))
- Template creation with PDF or DOCX and field tags API ([Guide](https://www.docuseal.com/guides/use-embedded-text-field-tags-in-the-pdf-to-create-a-fillable-form))
- Embedded signing form ([React](https://github.com/docusealco/docuseal-react), [Vue](https://github.com/docusealco/docuseal-vue), [Angular](https://github.com/docusealco/docuseal-angular) or [JavaScript](https://www.docuseal.com/docs/embedded))
- Embedded document form builder ([React](https://github.com/docusealco/docuseal-react), [Vue](https://github.com/docusealco/docuseal-vue), [Angular](https://github.com/docusealco/docuseal-angular) or [JavaScript](https://www.docuseal.com/docs/embedded))
- [Learn more](https://www.docuseal.com/pricing)

## Deploy

|Heroku|Railway|
|:--:|:---:|
| [<img alt="Deploy on Heroku" src="https://www.herokucdn.com/deploy/button.svg" height="40">](https://heroku.com/deploy?template=https://github.com/docusealco/docuseal-heroku) | [<img alt="Deploy on Railway" src="https://railway.app/button.svg" height="40">](https://railway.com/deploy/IGoDnc?referralCode=ruU7JR)|
|**DigitalOcean**|**Render**|
| [<img alt="Deploy on DigitalOcean" src="https://www.deploytodo.com/do-btn-blue.svg" height="40">](https://cloud.digitalocean.com/apps/new?repo=https://github.com/docusealco/docuseal-digitalocean/tree/master&refcode=421d50f53990) | [<img alt="Deploy to Render" src="https://render.com/images/deploy-to-render-button.svg" height="40">](https://render.com/deploy?repo=https://github.com/docusealco/docuseal-render)

#### Docker

```sh
docker run --name docuseal -p 3000:3000 -v.:/data docuseal/docuseal
```

By default DocuSeal docker container uses an SQLite database to store data and configurations. Alternatively, it is possible to use PostgreSQL or MySQL databases by specifying the `DATABASE_URL` env variable.

#### Docker Compose

Download docker-compose.yml into your private server:
```sh
curl https://raw.githubusercontent.com/docusealco/docuseal/master/docker-compose.yml > docker-compose.yml
```

Run the app under a custom domain over https using docker compose (make sure your DNS points to the server to automatically issue ssl certs with Caddy):
```sh
sudo HOST=your-domain-name.com docker compose up
```

## For Businesses
### Integrate seamless document signing into your web or mobile apps with DocuSeal

At DocuSeal we have expertise and technologies to make documents creation, filling, signing and processing seamlessly integrated with your product. We specialize in working with various industries, including **Banking, Healthcare, Transport, Real Estate, eCommerce, KYC, CRM, and other software products** that require bulk document signing. By leveraging DocuSeal, we can assist in reducing the overall cost of developing and processing electronic documents while ensuring security and compliance with local electronic document laws.

[Book a Meeting](https://www.docuseal.com/contact)

## License

Distributed under the AGPLv3 License with Section 7(b) Additional Terms. See [LICENSE](https://github.com/docusealco/docuseal/blob/master/LICENSE) and [LICENSE_ADDITIONAL_TERMS](https://github.com/docusealco/docuseal/blob/master/LICENSE_ADDITIONAL_TERMS) for more information.
Unless otherwise noted, all files © 2023-2026 DocuSeal LLC.

## Tools

- [Signature Maker](https://www.docuseal.com/online-signature)
- [Sign Document Online](https://www.docuseal.com/sign-documents-online)
- [Fill PDF Online](https://www.docuseal.com/fill-pdf)
