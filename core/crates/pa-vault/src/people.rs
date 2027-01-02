// SPDX-License-Identifier: MPL-2.0
//! Who is there: locks, devices, sessions and questions of televisions.

use pa_library::profiles::{hash_secret, pin_matches};
use rusqlite::{OptionalExtension as _, params};
use sha2::{Digest as _, Sha256};
use zeroize::Zeroizing;

use crate::crypt::{self, Sealed, random};
use crate::{Error, Inner, Result, Vault};

/// Works once.
pub type Challenge = [u8; 32];

/// What a proof is for; one cannot be used for another.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum Purpose {
    /// A new person sets the first lock.
    Create = 1,
    Open = 2,
    /// A phone opens for the television that asked.
    OpenOther = 3,
    /// A new lock.
    Change = 4,
    /// The recovery code.
    Recover = 5,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Lock {
    /// 4 to 8 digits.
    Pin,
    /// 6 to 128 characters.
    Password,
}

impl Lock {
    fn of(secret: &str) -> Result<Self> {
        let n = secret.chars().count();
        if secret.bytes().all(|b| b.is_ascii_digit()) && (4..=8).contains(&n) {
            Ok(Self::Pin)
        } else if (6..=128).contains(&n) {
            Ok(Self::Password)
        } else {
            Err(Error::Invalid("lock"))
        }
    }
}

/// An open vault, for one person on one device.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Session {
    pub token: String,
    pub person: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DeviceInfo {
    pub id: String,
    pub name: String,
    pub added: i64,
}

/// A question of a television: `secret` is for the one who asked only.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Asked {
    pub id: [u8; 16],
    pub secret: [u8; 32],
}

/// A question as the phones of the person show it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pending {
    pub id: [u8; 16],
    pub asker: String,
    pub challenge: Challenge,
    pub until: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AskState {
    Waiting,
    Opened(Session),
    /// «That was not me».
    Refused,
    /// Too late, taken back, or opened another way.
    Gone,
}

pub(crate) struct Given {
    purpose: Purpose,
    until: i64,
}

pub(crate) struct Open {
    pub person: String,
    device: Option<String>,
    /// Opened by a phone for a television: looks at files, manages nothing.
    guest: bool,
    until: i64,
}

pub(crate) struct Ask {
    person: String,
    asker: String,
    challenge: Challenge,
    secret: [u8; 32],
    until: i64,
    state: AskState,
}

const CHALLENGE_MS: i64 = 2 * 60_000;
const ASK_MS: i64 = 2 * 60_000;
/// Closes after this long without a request.
const IDLE_MS: i64 = 10 * 60_000;
/// Challenges nobody answered; more are not kept.
const MAX_CHALLENGES: usize = 4096;
const MAX_NAME: usize = 128;
/// Wrong locks before the pauses begin, and the pauses.
const FREE_TRIES: i64 = 5;
const PAUSES_MS: [i64; 6] = [30_000, 60_000, 300_000, 900_000, 3_600_000, 14_400_000];

fn digest(token: &[u8]) -> [u8; 32] {
    Sha256::digest(token).into()
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|b| format!("{b:02x}")).collect()
}

fn named(text: &str) -> Result<&str> {
    let ok = !text.is_empty() && text.len() <= MAX_NAME && !text.chars().any(char::is_control);
    ok.then_some(text).ok_or(Error::Invalid("name"))
}

/// Without what a person adds or mixes up when reading it aloud.
fn plain_code(code: &str) -> Zeroizing<String> {
    Zeroizing::new(
        code.chars()
            .filter(char::is_ascii_alphanumeric)
            .map(|c| match c.to_ascii_uppercase() {
                'O' => '0',
                'I' | 'L' => '1',
                c => c,
            })
            .collect(),
    )
}

/// 125 bits, in groups of five.
fn new_code() -> Result<String> {
    const SIGNS: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";
    let bytes = random::<25>()?;
    let signs: Vec<char> = bytes
        .iter()
        .map(|b| char::from(SIGNS[usize::from(b % 32)]))
        .collect();
    Ok(signs
        .chunks(5)
        .map(|c| c.iter().collect::<String>())
        .collect::<Vec<_>>()
        .join("-"))
}

impl Inner {
    fn spend(&mut self, challenge: &Challenge, purpose: Purpose, now: i64) -> Result<()> {
        match self.challenges.remove(challenge) {
            Some(g) if g.purpose == purpose && g.until > now => Ok(()),
            _ => Err(Error::Refused),
        }
    }

    fn begin(
        &mut self,
        person: &str,
        device: Option<String>,
        guest: bool,
        now: i64,
    ) -> Result<Session> {
        let token = hex(&random::<32>()?);
        self.sessions.retain(|_, s| s.until > now);
        self.sessions.insert(
            digest(token.as_bytes()),
            Open {
                person: person.to_owned(),
                device,
                guest,
                until: now + IDLE_MS,
            },
        );
        Ok(Session {
            token,
            person: person.to_owned(),
        })
    }

    /// Who has the session; every use keeps it open.
    pub(crate) fn person(&mut self, token: &str, now: i64) -> Result<String> {
        let s = self
            .sessions
            .get_mut(&digest(token.as_bytes()))
            .filter(|s| s.until > now)
            .ok_or(Error::Closed)?;
        s.until = now + IDLE_MS;
        Ok(s.person.clone())
    }

    /// [`Inner::person`], not on a television a phone opened.
    pub(crate) fn manager(&mut self, token: &str, now: i64) -> Result<String> {
        let person = self.person(token, now)?;
        if self.sessions[&digest(token.as_bytes())].guest {
            return Err(Error::ReadOnly);
        }
        Ok(person)
    }

    pub(crate) fn exists(&self, person: &str) -> Result<bool> {
        Ok(self.conn.query_row(
            "SELECT EXISTS (SELECT 1 FROM people WHERE id = ?1)",
            params![person],
            |r| r.get(0),
        )?)
    }

    /// Counts a try before it is checked: a hundred at once are a hundred.
    fn try_lock(&self, person: &str, now: i64) -> Result<(String, Vec<u8>)> {
        let row: Option<(String, Vec<u8>, i64, i64)> = self
            .conn
            .query_row(
                "SELECT lock_hash, recovery, fails, wait_until FROM people WHERE id = ?1",
                params![person],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
            )
            .optional()?;
        let (hash, recovery, fails, wait) = row.ok_or(Error::Refused)?;
        // A clock set back must not lock the owner out for longer.
        let longest = PAUSES_MS[PAUSES_MS.len() - 1];
        let left = (wait - now).min(longest);
        if left > 0 {
            return Err(Error::Wait(left));
        }
        let fails = fails + 1;
        let pause = usize::try_from(fails - FREE_TRIES)
            .ok()
            .map_or(0, |n| PAUSES_MS[n.min(PAUSES_MS.len() - 1)]);
        self.conn.execute(
            "UPDATE people SET fails = ?2, wait_until = ?3 WHERE id = ?1",
            params![person, fails, now + pause],
        )?;
        Ok((hash, recovery))
    }

    fn let_in(&self, person: &str) -> Result<()> {
        self.conn.execute(
            "UPDATE people SET fails = 0, wait_until = 0 WHERE id = ?1",
            params![person],
        )?;
        Ok(())
    }

    /// Questions of `person` still waiting are over: the phones take their
    /// notices away.
    fn take_back(&mut self, person: &str) {
        for a in self.asks.values_mut() {
            if a.person == person && a.state == AskState::Waiting {
                a.state = AskState::Gone;
            }
        }
    }

    fn device(&self, id: &str) -> Result<(String, Vec<u8>)> {
        self.conn
            .query_row(
                "SELECT person, key FROM devices WHERE id = ?1",
                params![id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?
            .ok_or(Error::Refused)
    }
}

impl Vault {
    /// Something to answer for `purpose`.
    ///
    /// # Errors
    ///
    /// No random numbers.
    pub fn challenge(&self, purpose: Purpose) -> Result<Challenge> {
        let (now, c) = (self.now(), random()?);
        let mut inner = self.lock();
        if inner.challenges.len() >= MAX_CHALLENGES {
            inner.challenges.retain(|_, g| g.until > now);
        }
        if inner.challenges.len() >= MAX_CHALLENGES {
            return Err(Error::Wait(CHALLENGE_MS));
        }
        inner.challenges.insert(
            c,
            Given {
                purpose,
                until: now + CHALLENGE_MS,
            },
        );
        Ok(c)
    }

    /// Whether `person` has a place here, and behind what.
    ///
    /// # Errors
    ///
    /// The database.
    pub fn lock_of(&self, person: &str) -> Result<Option<Lock>> {
        let kind: Option<String> = self
            .lock()
            .conn
            .query_row(
                "SELECT lock_kind FROM people WHERE id = ?1",
                params![person],
                |r| r.get(0),
            )
            .optional()?;
        Ok(kind.map(|k| {
            if k == "pin" {
                Lock::Pin
            } else {
                Lock::Password
            }
        }))
    }

    /// A place for a new person; the second value is the recovery code, shown
    /// once.
    ///
    /// # Errors
    ///
    /// [`Error::Exists`] for a person who has one.
    pub fn create(&self, person: &str, lock: &Sealed) -> Result<(Session, String)> {
        named(person)?;
        let now = self.now();
        self.lock().spend(&lock.challenge, Purpose::Create, now)?;
        let secret = self.keys.open(lock, Purpose::Create, person)?;
        let (kind, hash) = hashed(&secret)?;
        let code = new_code()?;
        let space = Zeroizing::new(random::<32>()?);
        let wrapped = crypt::lock(&self.keys.wrap, &space_aad(person), space.as_ref())?;
        let mut inner = self.lock();
        if inner.exists(person)? {
            return Err(Error::Exists);
        }
        let tx = inner.conn.transaction()?;
        tx.execute(
            "INSERT INTO nodes (owner, folder, name, tags, created, changed)
             VALUES (?1, 1, x'', x'', ?2, ?2)",
            params![person, now],
        )?;
        let root = tx.last_insert_rowid();
        tx.execute(
            "INSERT INTO people (id, lock_kind, lock_hash, recovery, space_key, root)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
            params![
                person,
                kind,
                hash,
                digest(plain_code(&code).as_bytes()),
                wrapped,
                root
            ],
        )?;
        tx.commit()?;
        Ok((inner.begin(person, None, false, now)?, code))
    }

    /// Opens with the PIN or the password.
    ///
    /// # Errors
    ///
    /// [`Error::Refused`], or [`Error::Wait`] after too many wrong ones.
    pub fn open_with_lock(&self, person: &str, lock: &Sealed) -> Result<Session> {
        let now = self.now();
        let (secret, hash) = {
            let mut inner = self.lock();
            inner.spend(&lock.challenge, Purpose::Open, now)?;
            let secret = self.keys.open(lock, Purpose::Open, person)?;
            (secret, inner.try_lock(person, now)?.0)
        };
        // Slow on purpose, so without holding up the others.
        if !pin_matches(&hash, &secret) {
            return Err(Error::Refused);
        }
        let mut inner = self.lock();
        inner.let_in(person)?;
        inner.take_back(person);
        inner.begin(person, None, false, now)
    }

    /// Opens with the key of a device that was let in before.
    ///
    /// # Errors
    ///
    /// [`Error::Refused`].
    pub fn open_with_device(
        &self,
        device: &str,
        challenge: &Challenge,
        signature: &[u8; 64],
    ) -> Result<Session> {
        let now = self.now();
        let mut inner = self.lock();
        inner.spend(challenge, Purpose::Open, now)?;
        let (person, key) = inner.device(device)?;
        if !crypt::proven(&key, Purpose::Open, challenge, &person, "", signature) {
            return Err(Error::Refused);
        }
        inner.let_in(&person)?;
        inner.begin(&person, Some(device.to_owned()), false, now)
    }

    /// From now on `device` opens with its own key.
    ///
    /// # Errors
    ///
    /// [`Error::Exists`] for a device of another person.
    pub fn add_device(&self, token: &str, device: &str, name: &str, key: &[u8; 32]) -> Result<()> {
        named(device)?;
        named(name)?;
        ed25519_dalek::VerifyingKey::from_bytes(key)
            .ok()
            .filter(|k| !k.is_weak())
            .ok_or(Error::Invalid("key"))?;
        let now = self.now();
        let mut inner = self.lock();
        let person = inner.manager(token, now)?;
        let n = inner.conn.execute(
            "INSERT INTO devices (id, person, name, key, added) VALUES (?1, ?2, ?3, ?4, ?5)
             ON CONFLICT (id) DO UPDATE SET name = excluded.name, key = excluded.key
             WHERE person = excluded.person",
            params![device, person, name, key, now],
        )?;
        if n == 1 { Ok(()) } else { Err(Error::Exists) }
    }

    /// # Errors
    ///
    /// [`Error::Closed`].
    pub fn devices(&self, token: &str) -> Result<Vec<DeviceInfo>> {
        let now = self.now();
        let mut inner = self.lock();
        let person = inner.person(token, now)?;
        let mut q = inner
            .conn
            .prepare("SELECT id, name, added FROM devices WHERE person = ?1 ORDER BY added, id")?;
        let all = q
            .query_map(params![person], |r| {
                Ok(DeviceInfo {
                    id: r.get(0)?,
                    name: r.get(1)?,
                    added: r.get(2)?,
                })
            })?
            .collect::<Result<_, _>>()?;
        Ok(all)
    }

    /// A lost phone: its key and what it has open are over.
    ///
    /// # Errors
    ///
    /// [`Error::NotFound`] for none of this person's.
    pub fn remove_device(&self, token: &str, device: &str) -> Result<()> {
        let now = self.now();
        let mut inner = self.lock();
        let person = inner.manager(token, now)?;
        let n = inner.conn.execute(
            "DELETE FROM devices WHERE id = ?1 AND person = ?2",
            params![device, person],
        )?;
        if n == 0 {
            return Err(Error::NotFound);
        }
        inner
            .sessions
            .retain(|_, s| s.device.as_deref() != Some(device));
        Ok(())
    }

    /// A new lock, from an open vault: how a forgotten PIN is replaced on a
    /// phone that opens by face. Everything else of the person closes.
    ///
    /// # Errors
    ///
    /// [`Error::Invalid`] for one too short.
    pub fn change_lock(&self, token: &str, lock: &Sealed) -> Result<()> {
        let now = self.now();
        let person = {
            let mut inner = self.lock();
            let person = inner.manager(token, now)?;
            inner.spend(&lock.challenge, Purpose::Change, now)?;
            person
        };
        let (kind, hash) = hashed(&self.keys.open(lock, Purpose::Change, &person)?)?;
        let mut inner = self.lock();
        inner.conn.execute(
            "UPDATE people SET lock_kind = ?2, lock_hash = ?3, fails = 0, wait_until = 0
             WHERE id = ?1",
            params![person, kind, hash],
        )?;
        let mine = digest(token.as_bytes());
        inner
            .sessions
            .retain(|id, s| *id == mine || s.person != person);
        Ok(())
    }

    /// Opens with the recovery code, which is used up; the next one comes
    /// back. The old lock stays until [`Vault::change_lock`].
    ///
    /// # Errors
    ///
    /// As [`Vault::open_with_lock`].
    pub fn recover(&self, person: &str, code: &Sealed) -> Result<(Session, String)> {
        let now = self.now();
        let mut inner = self.lock();
        inner.spend(&code.challenge, Purpose::Recover, now)?;
        let said = self.keys.open(code, Purpose::Recover, person)?;
        let (_, known) = inner.try_lock(person, now)?;
        if digest(plain_code(&said).as_bytes())[..] != known[..] {
            return Err(Error::Refused);
        }
        let next = new_code()?;
        inner.conn.execute(
            "UPDATE people SET recovery = ?2 WHERE id = ?1",
            params![person, digest(plain_code(&next).as_bytes())],
        )?;
        inner.let_in(person)?;
        Ok((inner.begin(person, None, false, now)?, next))
    }

    /// # Errors
    ///
    /// None: what is closed stays closed.
    pub fn close(&self, token: &str) -> Result<()> {
        self.lock().sessions.remove(&digest(token.as_bytes()));
        Ok(())
    }

    /// Everywhere, of the person of this session.
    ///
    /// # Errors
    ///
    /// [`Error::Closed`].
    pub fn close_all(&self, token: &str) -> Result<()> {
        let now = self.now();
        let mut inner = self.lock();
        let person = inner.person(token, now)?;
        inner.sessions.retain(|_, s| s.person != person);
        Ok(())
    }

    /// A television asks the phones of `person`. Only the last question
    /// counts.
    ///
    /// # Errors
    ///
    /// [`Error::Refused`] for a person without a phone that could answer.
    pub fn ask(&self, person: &str, asker: &str) -> Result<Asked> {
        named(asker)?;
        let now = self.now();
        let mut inner = self.lock();
        let phones: bool = inner.conn.query_row(
            "SELECT EXISTS (SELECT 1 FROM devices WHERE person = ?1)",
            params![person],
            |r| r.get(0),
        )?;
        if !phones {
            return Err(Error::Refused);
        }
        inner.asks.retain(|_, a| a.until + ASK_MS > now);
        inner.take_back(person);
        let asked = Asked {
            id: random()?,
            secret: random()?,
        };
        inner.asks.insert(
            asked.id,
            Ask {
                person: person.to_owned(),
                asker: asker.to_owned(),
                challenge: random()?,
                secret: asked.secret,
                until: now + ASK_MS,
                state: AskState::Waiting,
            },
        );
        Ok(asked)
    }

    /// What a phone of `person` has to answer; `None` takes its notice away.
    #[must_use]
    pub fn pending(&self, person: &str) -> Option<Pending> {
        let now = self.now();
        self.lock().asks.iter().find_map(|(id, a)| {
            (a.person == person && a.state == AskState::Waiting && a.until > now).then(|| Pending {
                id: *id,
                asker: a.asker.clone(),
                challenge: a.challenge,
                until: a.until,
            })
        })
    }

    /// A phone opens for the television whose name it showed.
    ///
    /// # Errors
    ///
    /// [`Error::Refused`], also when the question is over.
    pub fn answer(&self, ask: &[u8; 16], device: &str, signature: &[u8; 64]) -> Result<()> {
        let now = self.now();
        let mut inner = self.lock();
        let (person, key) = inner.device(device)?;
        let a = inner.asks.get(ask).ok_or(Error::Refused)?;
        let fits = a.person == person && a.state == AskState::Waiting && a.until > now;
        if !fits
            || !crypt::proven(
                &key,
                Purpose::OpenOther,
                &a.challenge,
                &person,
                &a.asker,
                signature,
            )
        {
            return Err(Error::Refused);
        }
        let session = inner.begin(&person, None, true, now)?;
        if let Some(a) = inner.asks.get_mut(ask) {
            a.state = AskState::Opened(session);
        }
        Ok(())
    }

    /// «That was not me». Needs no proof: it only closes.
    pub fn refuse(&self, ask: &[u8; 16]) {
        if let Some(a) = self.lock().asks.get_mut(ask)
            && a.state == AskState::Waiting
        {
            a.state = AskState::Refused;
        }
    }

    /// How the question stands, for the one who asked. An opened session is
    /// told once.
    #[must_use]
    pub fn asked(&self, asked: &Asked) -> AskState {
        let now = self.now();
        let mut inner = self.lock();
        let Some(a) = inner
            .asks
            .get_mut(&asked.id)
            .filter(|a| digest(&a.secret) == digest(&asked.secret))
        else {
            return AskState::Gone;
        };
        if a.state == AskState::Waiting && a.until <= now {
            a.state = AskState::Gone;
        }
        match &a.state {
            AskState::Opened(_) => std::mem::replace(&mut a.state, AskState::Gone),
            state => state.clone(),
        }
    }
}

pub(crate) fn space_aad(person: &str) -> Vec<u8> {
    format!("space\0{person}").into_bytes()
}

fn hashed(secret: &str) -> Result<(&'static str, String)> {
    let kind = match Lock::of(secret)? {
        Lock::Pin => "pin",
        Lock::Password => "password",
    };
    let hash = hash_secret(secret).map_err(|_| Error::Invalid("lock"))?;
    Ok((kind, hash))
}
