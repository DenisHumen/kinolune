// SPDX-License-Identifier: MPL-2.0
//! Accounts of the operating system (DIST-048, [`crate::system`]): on
//! Kinolune OS the people of the computer are the people of the media server.
//!
//! An account here is *linked* to a login name of the system (table
//! `system_users`, only on this server, not replicated). A linked account has
//! no password of its own: the system checks it, and says who administers.
//! Its PIN, its progress and its devices stay here.

use std::net::IpAddr;
use std::sync::atomic::Ordering;

use serde::Deserialize;

use super::store::{Store, User};
use super::{
    Auth, AuthError, Method, Principal, Role, Scope, Tokens, blocking, hex, lock, now_ms, random,
};
use crate::system::{Checked, valid_name};

const SYSTEMS: AuthError =
    AuthError::Conflict("this account belongs to the system: change it in Kinolune OS");

/// A person of the system.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct SystemUser {
    /// Login name.
    pub name: String,
    /// Administers the computer.
    pub admin: bool,
}

impl Auth {
    /// Whether the system says who may sign in.
    pub(crate) fn system_signs_in(&self) -> bool {
        self.inner.passwords.is_some()
    }

    /// Refuses what only the system may change of a linked account.
    pub(super) fn not_linked(store: &Store, id: &str) -> Result<(), AuthError> {
        if store.system_name(id)?.is_some() {
            return Err(SYSTEMS);
        }
        Ok(())
    }

    /// The account of `who`: the linked one, the one of the same name (from
    /// then on the system's: its own password goes), or a new one.
    fn linked(&self, store: &Store, who: &SystemUser) -> Result<User, AuthError> {
        let role = if who.admin { Role::Admin } else { Role::Member };
        let known = match store.system_user(&who.name)? {
            Some(id) => store.user(&id)?,
            None => None,
        };
        let (user, fresh) = match known {
            Some(user) => (user, false),
            None => match store.user_by_name(&who.name)? {
                Some(user) => {
                    store.set_credentials(&user.id, Some(None), None)?;
                    (user, true)
                }
                None => {
                    let user = User {
                        id: hex(&random::<16>()),
                        name: who.name.clone(),
                        role,
                        password_hash: None,
                        pin_hash: None,
                        created_ms: now_ms(),
                    };
                    if !store.insert_user(&user)? {
                        return Err(AuthError::Conflict("the name is taken"));
                    }
                    (user, true)
                }
            },
        };
        if fresh {
            store.link_system_user(&who.name, &user.id)?;
            tracing::info!(user = %user.id, "auth: an account of the system");
        }
        let changed = user.role != role;
        if changed {
            store.set_role(&user.id, role)?;
            // What a session may do is fixed when it opens.
            store.revoke_user_sessions(&user.id, None, "role changed", now_ms())?;
            tracing::info!(user = %user.id, ?role, "auth: role changed by the system");
        }
        if fresh || changed {
            self.accounts_changed();
        }
        store
            .user(&user.id)?
            .ok_or(AuthError::NotFound("no such user"))
    }

    /// Who a request through the door of the system is made by: `name`, an
    /// administrator signed in there. Blocking.
    fn door_principal(&self, name: &str) -> Result<Principal, AuthError> {
        if !valid_name(name) {
            return Err(AuthError::Unauthorized("not a login name"));
        }
        let store = self.store();
        let user = self.linked(
            &store,
            &SystemUser {
                name: name.to_owned(),
                admin: true,
            },
        )?;
        let mut open = lock(&self.inner.door_sessions);
        if let Some(id) = open.get(&user.id)
            && let Some(session) = store.session(id)?
            && session.revoked_ms.is_none()
        {
            return Ok(Principal {
                session_id: session.id,
                user_id: session.user_id,
                device_id: None,
                scope: session.scope,
                method: session.method,
            });
        }
        let session = Self::new_session(Some(&user), None, Method::Password);
        store.insert_session(&session)?;
        open.insert(user.id, session.id.clone());
        Ok(Principal {
            session_id: session.id,
            user_id: session.user_id,
            device_id: None,
            scope: Scope::Admin,
            method: session.method,
        })
    }

    /// [`Self::door_principal`] on the blocking pool.
    pub(crate) async fn door(&self, name: String) -> Result<Principal, AuthError> {
        let this = self.clone();
        blocking(move || this.door_principal(&name)).await
    }

    /// Everybody the system has. Who is gone is signed out here at once and
    /// the account waits, with its progress, for the same name to come back;
    /// who no longer administers stops administering.
    pub(crate) async fn system_users(&self, people: Vec<SystemUser>) -> Result<(), AuthError> {
        // Nobody at all is not news, it is a fault of whoever asks.
        if !people.iter().any(|p| p.admin) {
            return Err(AuthError::Invalid("no administrator among them".into()));
        }
        let this = self.clone();
        blocking(move || {
            let store = this.store();
            for (name, id) in store.system_links()? {
                match people.iter().find(|p| p.name == name) {
                    Some(who) => {
                        this.linked(&store, who)?;
                    }
                    None => {
                        store.unlink_system_user(&name)?;
                        store.revoke_user_sessions(&id, None, "gone from the system", now_ms())?;
                        store.set_family_sign_in(&id, false, now_ms())?;
                        tracing::info!(user = %id, "auth: gone from the system, signed out");
                    }
                }
            }
            Ok(())
        })
        .await
    }

    /// The password of `name` changed: every device asks again.
    pub(crate) async fn system_password_changed(&self, name: String) -> Result<(), AuthError> {
        let this = self.clone();
        blocking(move || {
            let store = this.store();
            if let Some(id) = store.system_user(&name)? {
                store.set_family_sign_in(&id, false, now_ms())?;
                store.revoke_user_sessions(&id, None, "credentials changed", now_ms())?;
            }
            Ok(())
        })
        .await
    }

    /// Whether the system checks the password of whoever types `name`, and
    /// under which login name: a linked account, or nobody known here yet.
    /// An account with a password of its own stays out of it.
    pub(super) fn system_name_for(
        &self,
        name: &str,
        user: Option<&User>,
    ) -> Result<Option<String>, AuthError> {
        if !self.system_signs_in() {
            return Ok(None);
        }
        if let Some(user) = user {
            if let Some(linked) = self.store().system_name(&user.id)? {
                return Ok(Some(linked));
            }
            if user.password_hash.is_some() {
                return Ok(None);
            }
        }
        // The system knows small letters only, a phone likes a capital one.
        let name = name.to_lowercase();
        Ok(valid_name(&name).then_some(name))
    }

    /// Signs in with the password of the system. Blocking.
    pub(super) fn system_login(
        &self,
        name: &str,
        password: &str,
        account: &str,
        address: IpAddr,
        device_id: Option<String>,
    ) -> Result<Tokens, AuthError> {
        let passwords = self
            .inner
            .passwords
            .as_ref()
            .ok_or(AuthError::Unauthorized("wrong name or password"))?;
        let admin = match passwords.check(name, password) {
            Ok(Checked::Admin) => true,
            Ok(Checked::Member) => false,
            Ok(Checked::No) => {
                self.failed(account, &format!("ip:{address}"));
                return Err(AuthError::Unauthorized("wrong name or password"));
            }
            Err(e) => {
                return Err(AuthError::Internal(format!("password check: {e}")));
            }
        };
        self.inner.limiter.succeed(account);
        let user = self.linked(
            &self.store(),
            &SystemUser {
                name: name.to_owned(),
                admin,
            },
        )?;
        self.inner.has_admin.fetch_or(admin, Ordering::AcqRel);
        tracing::info!(user = %user.id, device = ?device_id, "auth: signed in with the password of the system");
        self.open_session(Some(&user), device_id, Method::Password)
    }
}
