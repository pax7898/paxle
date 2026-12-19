# Paxle

Quiz a indizi per indovinare i film che Pasquale ha visto negli ultimi giorni. Ogni quiz ha indizi graduali, un numero limitato di tentativi, una classifica e, a fine gioco, la scheda completa del film.

App web statica, gratuita da ospitare: **GitHub Pages** (frontend) + **Supabase** (database, login, logica di gioco) + **TMDB** (dati dei film).

## Funzionalità

**Player**
- Registrazione con **nome utente e codice di invito** (nessuna email), accesso con nome utente e password.
- **Gioca**: card dei quiz attivi (numero, locandina nascosta fino a fine quiz, data e stato).
- Un solo indizio all'inizio; ogni risposta sbagliata ne sblocca uno. Suggerimenti TMDB mentre si scrive la risposta.
- **Salta indizio** sblocca subito il prossimo indizio senza rispondere (conta come un tentativo); **Mi arrendo** è disponibile in qualsiasi momento (nessun punto).
- Dal 6° indizio compaiono fotogrammi del film (toccali per ingrandirli).
- A fine quiz si apre la scheda del film (locandina, regia, cast, trama, note) e il percorso fatto.
- **Profilo**: avatar a scelta (archetipi del cinema, animazione e live action, mostrati in classifica) e statistiche personali.
- **Archivio** a griglia, **Classifica** in diretta, **Regole** con il punteggio.

**Admin**
- Cerca il film su TMDB con suggerimenti; titolo, titoli alternativi e scheda arrivano da TMDB, si scrivono solo gli indizi.
- Lista film con filtri per stato e ricerca; per ogni film: Modifica (indizi riordinabili, tentativi, note, programmazione), Bozza/Attiva, Concludi, Elimina (con annulla), Tentativi.
- Tentativi per giocatore: azzera tentativi, accetta una risposta come corretta.
- L'admin non partecipa al gioco: in Gioca e Archivio vede locandine, soluzione e indizi di ogni film.
- **Gestione utenti**: promuovi o declassa admin ed elimina utenti (con tutti i loro dati).
- **Utenti**: elenco di tutti gli iscritti con dati di registrazione (email, data, ultimo accesso), punti e film giocati; per ogni utente i film in card (3 per fila) con i suoi tentativi, da cui azzerare o accettare risposte.

## Architettura

```
Browser ── index.html (HTML + CSS + JS, nessuna build)
   │  supabase-js (URL + chiave publishable)
   ▼
Supabase ─ Auth (utenti, sessioni)
         ─ Postgres: tabelle + RLS + funzioni (la logica di gioco)
         ─ Realtime (notifica "ha appena indovinato")
         ─ estensione http ──► TMDB API (token salvato nel database)
GitHub Actions ─ ping.yml (tiene sveglio il progetto), backup.yml (export cifrato)
```

Principio di sicurezza: il browser non decide nulla. Soluzione, indizi bloccati, punteggi e controllo del codice di invito stanno nel database; il sito chiama solo funzioni che restituiscono la parte consentita.

## Struttura del repository

```
/
├── index.html              Intera applicazione (pubblicata da GitHub Pages)
├── logo.svg                Logo con il ciak
├── README.md               Questo file
├── .github/workflows/
│   ├── ping.yml            Chiama la funzione ping() lunedì e giovedì
│   └── backup.yml          Esporta e cifra lo schema public ogni domenica
├── database/
│   ├── schema.sql          Schema completo per un database nuovo
│   └── migrazioni/         Aggiornamenti incrementali (vedi sotto)
└── docs/                   Guide passo-passo (README_GUIDA, GUIDA_TMDB, MANUTENZIONE)
```

> **Non committare segreti.** `schema.sql` contiene i segnaposto `CAMBIA-QUESTO-CODICE` e `INSERISCI-IL-TOKEN-TMDB`: lasciali così nel repo e imposta i valori veri direttamente in Supabase (`update app_settings set value='...' where key='...'`). In `index.html` vanno solo URL del progetto e chiave *publishable*, pensata per essere pubblica.

## `index.html`

File unico, JavaScript vanilla, nessuna dipendenza da installare (supabase-js e font da CDN).

| Parte | Contenuto |
|---|---|
| Configurazione | `SUPABASE_URL`, `SUPABASE_KEY`, creazione del client `sb` |
| Stile (`<style>`) | Token colore (`--bg`, `--ink`, `--pink`, `--blue`), insegna, ciak, biglietti degli indizi, griglie di card, animazioni (`reveal`, `fall`), barra di navigazione in basso su mobile |
| Accesso | `boot()` legge la sessione e il profilo; `login()` gestisce accesso e registrazione (con codice di invito); un canale Realtime avvisa quando qualcuno indovina |
| Navigazione | `render()` disegna insegna e menu e smista tra `play`, `archive`, `board`, `rules`, `admin`. `openId` apre un singolo quiz |
| Player | `play()` card dei quiz attivi · `puzzle()` quiz in corso e pagina finale · `archive()` · `board()` · `profile()` · `rules()` |
| Admin | `admin()` schede Film / + Nuovo · `filmList()` lista e azioni · `editor()` indizi e programmazione · `newFilm()` ricerca TMDB e creazione · `attDetail()` tentativi per giocatore · `usersView()`, `userDetail()`, `userFilm()` vista Utenti |
| Utilità | `filmCard()` scheda film · `ticket()` e `shade()` indizi con scala di blu · `attList()` tentativi · `toast()` · `confetti()` · `esc()` (escape HTML) · `fmt()` date |

## Database (`database/schema.sql`)

**Tabelle**

| Tabella | Contenuto |
|---|---|
| `profiles` | Un profilo per utente: nome, ruolo (`admin` / `player`) |
| `movies` | Quiz: `num` progressivo, `status` (`draft`, `scheduled`, `active`, `closed`), `tmdb_id`, `max_attempts` (default 10), `publish_at`, `created_at` |
| `movie_answers` | Titolo corretto e alias accettati (**solo admin**) |
| `movie_clues` | Indizi con `position` e `kind` (`text` oppure `image`, per i fotogrammi) (**solo admin**) |
| `movie_details` | Scheda: anno, durata, generi, regia, cast, trama, locandina, note |
| `attempts` | Tentativi: utente, testo, esito |
| `solves` | Film indovinati: tentativi usati e punti (una riga per utente e film) |
| `giveups` | Chi si è arreso su un quiz |
| `app_settings` | Codice di invito e token TMDB (nessun accesso dal client) |

**Funzioni principali**

| Funzione | Cosa fa |
|---|---|
| `is_admin()` | Usata dalle regole RLS |
| `check_invite` (trigger) | Blocca la registrazione senza codice valido |
| `handle_new_user` (trigger) | Crea il profilo con il nome scelto |
| `set_movie_num` (trigger) | Assegna il numero progressivo al film |
| `get_puzzle(id)` | Stato del quiz per l'utente: indizi sbloccati (errori + 1), tentativi, titolo e scheda solo a fine quiz, numero totale indizi |
| `submit_guess(id, testo, tmdb_id)` | Verifica la risposta (per ID TMDB o per testo normalizzato con `norm()`), registra il tentativo, assegna i punti |
| `skip_clue(id)` | Salta l'indizio: registra un tentativo "Saltato" e sblocca il successivo |
| `give_up(id)` | Resa in qualsiasi momento (nessun punto) |
| `activate_due()` | Attiva i quiz programmati arrivati all'orario (chiamata dal sito) |
| `archive_list()` | Archivio con locandine mostrate solo se il film è concluso per l'utente |
| `tmdb_get / tmdb_movie / tmdb_latin` | Chiamate interne a TMDB: scheda, alias e nomi romanizzati |
| `tmdb_search / tmdb_preview / tmdb_frames / create_movie` | Ricerca, anteprima, fotogrammi candidati e creazione del quiz (solo admin) |
| `tmdb_suggest(testo)` | Suggerimenti per i player mentre scrivono |
| `admin_reset / admin_accept` | Azzera tentativi e resa di un giocatore; accetta una risposta come corretta |
| `admin_set_role / admin_delete_user` | Promuove/declassa un utente; elimina un utente e i suoi dati (solo admin, non su se stessi) |
| `admin_users()` | Elenco utenti con date di registrazione e ultimo accesso (solo admin, senza email) |
| `register / login_key` | Registrazione con nome utente + codice di invito; calcola l'identificativo interno di accesso |
| `admin_set_password` | L'admin reimposta la password di un utente (non c'è recupero via email) |
| `set_avatar(avatar)` | Imposta l'avatar del giocatore (chiave dell'elenco avatar dell'app) |
| `ping()` | Piccola lettura per tenere attivo il progetto |
| vista `leaderboard` | Somma dei punti per utente |

**Sicurezza**: RLS attiva su tutte le tabelle; i `grant` danno accesso alle tabelle, le policy decidono le righe. Le tabelle sensibili non hanno policy per i player e si leggono solo tramite funzioni `security definer`.

## Regole di gioco

- Indizi sbloccati = errori + 1. A tentativi finiti, a resa o a quiz chiuso si vedono tutti.
- Punti = `100 − 20 × errori`, minimo 20 (100, 80, 60, 40, 20…). Una sola vittoria per film.
- Il confronto per testo ignora maiuscole, accenti e punteggiatura; gli alias vengono da TMDB (titolo italiano e originale, alternativi IT/US/GB, traduzioni it/en, massimo 40).
- Ciclo di vita: `draft` → (`scheduled`) → `active` → `closed`. Eliminare un film elimina anche i suoi punti.

## Installazione in breve

1. Crea un progetto Supabase e disattiva "Allow new users to sign up" (gli account si creano solo dal sito, con il codice di invito).
2. Imposta in `schema.sql` codice di invito e token TMDB (Read Access Token), poi eseguilo nel SQL Editor.
3. Inserisci URL e chiave publishable in `index.html`, pubblica con GitHub Pages (branch `main`, cartella radice).
4. Registrati e diventa admin: `update profiles set role='admin' where norm(name)=norm('IlTuoNomeUtente');`
5. Facoltativo: segreti GitHub `SUPABASE_URL`, `SUPABASE_KEY`, `SUPABASE_DB_URL` (Session pooler), `BACKUP_PASSPHRASE` per ping e backup.

Per un database già esistente, esegui in ordine le migrazioni mancanti: TMDB → v2 (numerazione, programmazione, suggerimenti) → v3 (scheda a fine quiz) → v4 (10 tentativi) → v5 (resa) → v6 (archivio con locandine) → v7 (fotogrammi negli indizi) → v8 (resa sempre disponibile) → v9 (vista Utenti) → v10 (archivio completo per l'admin) → v11 (ruoli ed eliminazione utenti) → v12 (salta indizio) → v13 (accesso con nome utente, senza email) → v14 (avatar e profilo), più l'aggiornamento dei nomi romanizzati.

## Limiti noti

- Non esiste il recupero password via email: l'admin la reimposta dalla scheda utente.
- Piano gratuito Supabase: pausa dopo circa una settimana senza attività (il ping lo evita) e nessun backup automatico (lo fa `backup.yml`; il backup non include gli account).
- Il punteggio non dipende dal tempo.
- La romanizzazione dei nomi dipende dai nomi alternativi presenti su TMDB.

## Crediti

Questo prodotto usa le API di TMDB ma non è approvato né certificato da TMDB.
