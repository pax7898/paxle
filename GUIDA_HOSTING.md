# Paxle: guida completa all'hosting gratuito

Questa guida porta Paxle online da zero, senza costi, fino al primo film giocabile. Sostituisce le vecchie guide (`README_GUIDA`, `GUIDA_TMDB`, `MANUTENZIONE`).

**Cosa usiamo (tutto gratuito)**

| Servizio | A cosa serve |
|---|---|
| **GitHub** (con GitHub Pages) | Ospita il sito (`index.html`) e le automazioni |
| **Supabase** | Database, login e logica di gioco |
| **TMDB** | Dati dei film: titoli, schede, locandine, fotogrammi |

**Ti serve:** un account GitHub, un account Supabase (puoi entrare con GitHub), un account TMDB e un editor di testo (anche il Blocco note). Tempo: circa 40 minuti.

**Ordine dei passi:** A Supabase → B TMDB → C configurare il sito → D GitHub → E primo admin → F primo film → G ping e backup (facoltativo ma consigliato).

---

## A. Supabase: database e login

1. Vai su **supabase.com** → **Start your project** e accedi.
2. **New project**: scegli l'organizzazione, un nome (es. `paxle`), una **Database password** (salvala in un posto sicuro), come **Region** una europea (es. Frankfurt), piano **Free**. Premi **Create new project** e attendi un paio di minuti.
3. **Crea il database.** Nel menu a sinistra apri **SQL Editor → New query**. Apri `database/schema.sql` (dal repo o dai file scaricati), copia **tutto** il contenuto, incollalo e premi **Run**. Deve comparire "Success". Lo script crea tabelle, regole di sicurezza, funzioni di gioco, classifica, permessi, funzione di ping e integrazione TMDB.
4. **Imposta il codice di invito.** Il codice segreto serve a chi si registra. In una nuova query esegui (sostituendo il testo tra apici):
   ```sql
   update app_settings set value = 'IL-TUO-CODICE' where key = 'invite_code';
   ```
   Il codice non distingue maiuscole e minuscole. Lo cambi quando vuoi con la stessa riga: gli utenti già iscritti non sono toccati.
5. **Impostazioni di accesso.** **Authentication → Sign In / Providers**:
   - **disattiva "Allow new users to sign up"**: gli account si creano solo dal sito, con nome utente e codice di invito, senza email (la registrazione standard di Supabase chiede un'email e non serve);
   - lascia attivo il provider **Email** con password (è quello che gestisce l'accesso: dietro le quinte ogni utente ha un identificativo interno tipo `nome@paxle.invalid`, non reale e mai mostrato). **Save**.
6. **Opzionale, contro i bot:** **Authentication → Attack Protection** → abilita il CAPTCHA.
7. **Copia i due valori che servono al sito.**
   - **Project URL** (tipo `https://abcdefgh.supabase.co`): dal pulsante **Connect** in alto oppure da **Project Settings → Data API**.
   - **Publishable key** (inizia con `sb_publishable_`): **Project Settings → API Keys**. Se vedi solo le chiavi "legacy", usa **Create new API Keys**.
   - **Non usare mai** la chiave `secret` / `service_role`: dà accesso totale al database.

> Se lo script dà un errore sull'estensione `http`, vai in **Database → Extensions**, cerca `http`, attivala e riesegui lo script solo da quel punto.

## B. TMDB: dati dei film

1. Crea un account su **themoviedb.org** e conferma l'email.
2. Impostazioni del profilo → **API** → richiedi una chiave per uso personale/non commerciale.
3. Copia l'**API Read Access Token** (stringa lunga che inizia con `eyJ`), **non** la "API Key" corta.
4. In Supabase → **SQL Editor** esegui:
   ```sql
   update app_settings set value = 'IL-TUO-TOKEN-TMDB' where key = 'tmdb_token';
   ```
   Il token resta solo nel database: non va nel sito né su GitHub.

## C. Configura il sito

1. Apri `index.html` con l'editor di testo e cerca queste due righe, vicino all'inizio dello script:
   ```js
   const SUPABASE_URL = 'https://TUO-PROGETTO.supabase.co';
   const SUPABASE_KEY = 'TUA-CHIAVE-PUBLISHABLE';
   ```
2. Sostituisci i due valori con quelli copiati al punto A7. Salva. Gli apici e il punto e virgola devono restare.

La chiave *publishable* è pensata per essere pubblica: è sicuro che stia nel sito.

## D. GitHub: repository e hosting

1. **github.com** → **+** → **New repository**. Nome: `paxdle`. Visibilità **Public** (serve per GitHub Pages gratuito). **Create repository**.
2. **Carica i file.** Nel repo clicca **uploading an existing file** (o **Add file → Upload files**) e trascina:
   - `index.html` (quello configurato al punto C), `logo.svg`, `README.md`;
   - le cartelle `docs/` e `database/` (puoi trascinare le cartelle intere);
   - **Commit changes**.
   
   > Nel repo pubblico lascia in `database/schema.sql` i segnaposto: il codice di invito e il token veri li hai messi solo nel database, mai nei file.
3. **Crea le automazioni** (la cartella `.github` è nascosta nel Finder: Cmd+Shift+. la mostra, ma è più semplice crearla dal sito). **Add file → Create new file**, nel campo nome scrivi `.github/workflows/ping.yml` (le barre creano le cartelle), incolla il contenuto di `ping.yml`, **Commit changes**. Ripeti con `.github/workflows/backup.yml`.
4. **Attiva GitHub Pages.** **Settings → Pages** → **Source: Deploy from a branch** → **Branch `main`**, cartella **`/ (root)`** → **Save**.
5. Attendi 1-2 minuti e ricarica. In alto compare l'indirizzo del sito: `https://TUO-UTENTE.github.io/paxdle/`. Aprilo: devi vedere l'insegna **Paxdle** con la schermata di accesso. **Questo è l'indirizzo da dare agli amici, insieme al codice di invito.**
6. **Supabase → Authentication → URL Configuration:** imposta **Site URL** sull'indirizzo del sito e **Save**.

*(Facoltativo: un dominio tuo si collega da Settings → Pages → Custom domain.)*

## E. Il tuo primo accesso come admin

1. Apri il sito → **Crea un account** → nome utente (è anche il nome in classifica), **codice di invito**, password (almeno 6 caratteri) → **Registrati**.
2. In Supabase → **SQL Editor** esegui, con il tuo nome utente:
   ```sql
   update profiles set role = 'admin' where norm(name) = norm('IlTuoNomeUtente');
   ```
3. Ricarica il sito (Cmd+Shift+R): compare la scheda **Admin**.

## F. Il primo film

1. **Admin → + Nuovo**: scrivi il titolo (da 3 lettere compaiono i suggerimenti) e scegli il film. Controlla la scheda e i *Titoli accettati*.
2. Scrivi gli **indizi di testo**, uno per riga, dal più vago al più chiaro (consigliati 5).
3. Scegli i **fotogrammi** (fino a 5, sono gli indizi dal 6 al 10): quelli migliori sono già preselezionati, puoi cambiarli o incollare un link.
4. Controlla i tentativi (10 di default) e le note. **Salva come bozza**.
5. Nella scheda **Film**, premi **Attiva**: il quiz compare in **Gioca**.
6. Prova da una finestra in incognito: registra un secondo utente con il codice, sbaglia (si sblocca un indizio) e poi indovina.

Dalla scheda **Film** puoi anche modificare indizi e fotogrammi, programmare l'uscita, concludere o eliminare un film e vedere i tentativi. Da **Utenti** gestisci iscritti, ruoli e tentativi.

## G. Ping e backup (consigliati)

Il piano gratuito di Supabase mette in pausa il progetto dopo circa una settimana senza attività e non fa backup automatici. Le due automazioni risolvono entrambe le cose.

1. **GitHub → Settings → Secrets and variables → Actions → New repository secret.** Crea quattro segreti, nome esatto:

   | Nome | Valore |
   |---|---|
   | `SUPABASE_URL` | Project URL (senza `/` finale) |
   | `SUPABASE_KEY` | La publishable key |
   | `SUPABASE_DB_URL` | In Supabase, **Connect → Session pooler**: copia l'indirizzo `postgresql://postgres.…@…pooler.supabase.com:5432/postgres` e sostituisci `[YOUR-PASSWORD]` con la password del database. Se l'hai persa: **Project Settings → Database → Reset database password**. Meglio una password di sole lettere e numeri. |
   | `BACKUP_PASSPHRASE` | Una frase lunga inventata da te. **Salvala**: senza non apri i backup. |

   > Non usare la stringa "Direct connection" (`db.…supabase.co`): è solo IPv6 e dai server di GitHub non funziona.

2. In `backup.yml` controlla la riga `PG_VERSION: '17'`: deve coincidere con la versione principale di Postgres del tuo progetto (**Project Settings → Infrastructure**).
3. **Prova:** scheda **Actions** → **Ping Supabase** → **Run workflow**: deve diventare verde. Poi **Backup database** → **Run workflow**. A fine esecuzione, in fondo, compare l'archivio `paxdle-backup` da scaricare.
4. **Aprire un backup** (Mac, dopo `brew install gnupg`):
   ```
   gpg --decrypt paxdle-AAAA-MM-GG.sql.gz.gpg | gunzip > backup.sql
   ```
   Il backup è cifrato perché il repo è pubblico. Contiene le tabelle del gioco, non gli account di accesso.

---

## Aggiornare l'app

- **Modifiche al sito:** su GitHub apri `index.html` → matita → incolla il nuovo contenuto → **Commit changes**. Dopo 1-2 minuti è online. Ricorda di tenere il tuo `SUPABASE_URL` e `SUPABASE_KEY` nel file.
- **Modifiche al database:** quando una versione richiede una migrazione, apri il file in `database/migrazioni/` e eseguilo nel SQL Editor. Su un database già esistente esegui in ordine quelle mancanti. Con un database nuovo basta `schema.sql`, che le contiene già tutte.
- **Se la pagina non cambia:** apri il sito in finestra privata o svuota la cache (Safari: Sviluppo → Svuota cache) e controlla in **Actions** che la pubblicazione sia verde.

## Se qualcosa non funziona

| Cosa vedi | Causa probabile | Cosa fare |
|---|---|---|
| Vedi solo la frase di attribuzione a TMDB | Errore nel JavaScript, di solito URL o chiave sbagliati o file tagliato | Controlla le due righe del punto C; apri la Console del browser (Safari: Cmd+Opt+C) e leggi l'errore |
| "Codice di invito non valido" | Codice diverso da quello nel database | `select value from app_settings where key='invite_code';` e riprova |
| "Nome utente già in uso" | Esiste già un nome uguale (maiuscole, spazi e accenti non contano) | Scegli un altro nome |
| Password dimenticata | Non c'è recupero via email | Admin → Utenti → scheda utente → **Reimposta password** |
| `permission denied for table …` | Permessi non assegnati | Riesegui la parte finale di `schema.sql` (blocco `grant`) |
| Token TMDB non configurato | Segnaposto ancora presente | Esegui l'`update` del punto B4 |
| TMDB errore 401 | Hai usato la API Key corta | Serve il Read Access Token (`eyJ…`) |
| Nessun suggerimento in ricerca | Estensione `http` non attiva o token errato | Database → Extensions → `http`; controlla il token |
| Una pagina cambia ma il sito no | Cache o pubblicazione in corso | Finestra privata; controlla Actions |
| Il progetto è lento al primo accesso | Era in pausa per inattività | Si riavvia da solo in 10-30 secondi; il ping lo evita |
| Un workflow è rosso | Segreto mancante o errato | Apri l'esecuzione, leggi il log e correggi il segreto |

Se non basta, copia il messaggio d'errore esatto: dice quasi sempre dove guardare.

## Limiti del piano gratuito (verificati a dicembre 2026)

- Supabase: 500 MB di database, 5 GB di banda al mese, 50.000 utenti attivi mensili: abbondanti per un gruppo di amici. Pausa dopo circa una settimana di inattività, nessun backup giornaliero incluso.
- GitHub Pages gratuito richiede un repository pubblico.
- Le automazioni di GitHub si disattivano dopo 60 giorni senza modifiche al repo: se succede, in **Actions** premi **Enable workflow**.
- I limiti dei piani gratuiti possono cambiare: se qualcosa non torna, controlla le pagine dei prezzi dei servizi.

## Promemoria di sicurezza

- Non pubblicare mai la chiave `secret` / `service_role`, la password del database, il token TMDB o il codice di invito.
- Nel repo pubblico ci sono solo URL e chiave *publishable* (pensata per essere pubblica).
- Con la registrazione standard di Supabase disattivata, nessuno può creare account senza il codice di invito.
- Usa i segreti di GitHub per le automazioni.

---

*Questo prodotto usa le API di TMDB ma non è approvato né certificato da TMDB.*
