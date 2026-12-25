//! The bridge transports bounded JSON with Base64 binary fields. Secret snapshots
//! returned by this module belong only in the encrypted on-device database or
//! platform secure storage; never send them to Supabase.

use anyhow::{anyhow, bail, ensure, Context, Result};
use argon2::{Algorithm, Argon2, Params, Version};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use chacha20poly1305::{
    aead::{Aead, KeyInit, Payload},
    ChaCha20Poly1305, Nonce,
};
use ed25519_dalek::SigningKey;
use hkdf::Hkdf;
use openmls::prelude::*;
use openmls_basic_credential::SignatureKeyPair;
use openmls_rust_crypto::OpenMlsRustCrypto;
use openmls_traits::signatures::Signer as MlsSigner;
use openmls_traits::OpenMlsProvider;
use rand::{rngs::OsRng, RngCore};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::HashSet;
use tls_codec::{Deserialize as TlsDeserialize, Serialize as TlsSerialize};
use zeroize::Zeroizing;

const SUITE: Ciphersuite = Ciphersuite::MLS_128_DHKEMX25519_CHACHA20POLY1305_SHA256_Ed25519;
const MAX_REQUEST_BYTES: usize = 16 * 1024 * 1024;
const MAX_MESSAGE_BYTES: usize = 32 * 1024;
const MAX_WIRE_BYTES: usize = 256 * 1024;
const MAX_FILE_BYTES: usize = 8 * 1024 * 1024;
const SNAPSHOT_VERSION: u16 = 1;

/// Async FRB worker entry point. Only encrypted wire values leave this boundary
/// for networking; callers must persist every returned state before transmission.
pub fn crypto_call(request: String) -> Result<String> {
    ensure!(
        request.len() <= MAX_REQUEST_BYTES,
        "Crypto request exceeds size limit"
    );
    let request = Zeroizing::new(request);
    let data: Value = serde_json::from_str(&request).context("Invalid crypto request")?;
    let result = dispatch(&data)?;
    serde_json::to_string(&result).context("Crypto response serialization failed")
}

fn dispatch(v: &Value) -> Result<Value> {
    match field(v, "op")? {
        "generate_identity" => generate_identity(),
        "fresh_key_package" => fresh_key_package(field(v, "identity")?),
        "derive_private_room_keys" => {
            derive_private_room_keys(field(v, "password")?, &binary(v, "salt", 64)?)
        }
        "random_bytes" => {
            let length = v["length"].as_u64().context("Missing random byte length")?;
            ensure!((1..=1024).contains(&length), "Invalid random byte length");
            let mut bytes = Zeroizing::new(vec![0; length as usize]);
            OsRng.fill_bytes(&mut bytes);
            Ok(json!({"bytes": B64.encode(&bytes)}))
        }
        "create_mls_group" => create_mls_group(field(v, "identity")?, field(v, "room_id")?),
        "encrypt_message" => encrypt_message(field(v, "group_state")?, field(v, "plaintext")?),
        "decrypt_message" => decrypt_message(
            field(v, "group_state")?,
            &binary(v, "ciphertext", MAX_WIRE_BYTES)?,
        ),
        "add_member" => add_member(
            field(v, "group_state")?,
            &binary(v, "key_package", MAX_WIRE_BYTES)?,
            v["expected_member"].as_str(),
        ),
        "join_group" => join_group(
            field(v, "identity")?,
            &binary(v, "welcome", MAX_WIRE_BYTES)?,
        ),
        "process_commit" => process_commit(
            field(v, "group_state")?,
            &binary(v, "commit", MAX_WIRE_BYTES)?,
            v["expected_sender"].as_str(),
        ),
        "update_group" => update_group(field(v, "group_state")?),
        "remove_member" => remove_member(field(v, "group_state")?, field(v, "member_key")?),
        "members" => members(field(v, "group_state")?),
        "seal" => seal(
            &binary(v, "key", 32)?,
            &binary(v, "plaintext", MAX_WIRE_BYTES)?,
            field(v, "aad")?,
        ),
        "open" => open(
            &binary(v, "key", 32)?,
            &binary(v, "ciphertext", MAX_WIRE_BYTES + 28)?,
            field(v, "aad")?,
        ),
        "encrypt_file" => encrypt_file(
            &binary(v, "plaintext", MAX_FILE_BYTES)?,
            field(v, "aad")?,
        ),
        "decrypt_file" => decrypt_file(
            &binary(v, "key", 32)?,
            &binary(v, "ciphertext", MAX_FILE_BYTES + 28)?,
            field(v, "aad")?,
            v["sha256"].as_str(),
        ),
        "verify_key" => {
            let key = Zeroizing::new(binary(v, "auth_key", 32)?);
            ensure!(key.len() == 32, "Invalid authentication key length");
            Ok(json!({"verifier": hex::encode(Sha256::digest(&key))}))
        }
        "sign" => {
            let device = Device::load(field(v, "identity")?)?;
            let message = binary(v, "message", MAX_WIRE_BYTES)?;
            let signature = device
                .signer
                .sign(&message)
                .map_err(|_| anyhow!("Envelope signing failed"))?;
            Ok(json!({"signature": B64.encode(signature)}))
        }
        "verify" => {
            let key: [u8; 32] = binary(v, "public_key", 32)?
                .try_into()
                .map_err(|_| anyhow!("Invalid Ed25519 public key length"))?;
            let key = ed25519_dalek::VerifyingKey::from_bytes(&key)
                .map_err(|_| anyhow!("Invalid Ed25519 public key"))?;
            let signature = ed25519_dalek::Signature::from_slice(&binary(v, "signature", 64)?)
                .map_err(|_| anyhow!("Invalid Ed25519 signature length"))?;
            let message = binary(v, "message", MAX_WIRE_BYTES)?;
            Ok(json!({"valid": key.verify_strict(&message, &signature).is_ok()}))
        }
        _ => bail!("Unsupported crypto operation"),
    }
}

fn field<'a>(v: &'a Value, name: &str) -> Result<&'a str> {
    v[name]
        .as_str()
        .ok_or_else(|| anyhow!("Missing string field: {name}"))
}

fn binary(v: &Value, name: &str, limit: usize) -> Result<Vec<u8>> {
    decode(field(v, name)?, limit)
}

fn decode(text: &str, limit: usize) -> Result<Vec<u8>> {
    ensure!(
        text.len() <= limit.div_ceil(3) * 4 + 4,
        "Binary input exceeds size limit"
    );
    let bytes = B64.decode(text).context("Invalid Base64 encoding")?;
    ensure!(bytes.len() <= limit, "Binary input exceeds size limit");
    Ok(bytes)
}

/// Versioned snapshot of the *entire* OpenMLS provider, including single-use
/// KeyPackage HPKE private keys, ratchet secrets and the identity signing key.
/// Do not use serde's JSON object encoding for binary map keys.
#[derive(Serialize, Deserialize)]
struct Snapshot {
    version: u16,
    signer: SignatureKeyPair,
    credential: CredentialWithKey,
    group_id: Option<Vec<u8>>,
    storage: Vec<(Vec<u8>, Vec<u8>)>,
}

struct Device {
    provider: OpenMlsRustCrypto,
    signer: SignatureKeyPair,
    credential: CredentialWithKey,
    group_id: Option<GroupId>,
}

impl Device {
    fn load(encoded: &str) -> Result<Self> {
        let bytes = Zeroizing::new(decode(encoded, MAX_REQUEST_BYTES)?);
        let s: Snapshot = serde_json::from_slice(&bytes).context("Invalid device snapshot")?;
        ensure!(
            s.version == SNAPSHOT_VERSION,
            "Unsupported device snapshot version"
        );
        ensure!(
            s.signer.to_public_vec() == s.credential.signature_key.as_slice(),
            "Invalid identity snapshot"
        );
        validate_credential(&s.credential.credential, &s.signer.to_public_vec())?;
        let provider = OpenMlsRustCrypto::default();
        {
            let mut store = provider
                .storage()
                .values
                .write()
                .map_err(|_| anyhow!("Storage lock unavailable"))?;
            store.extend(s.storage);
        }
        Ok(Self {
            provider,
            signer: s.signer,
            credential: s.credential,
            group_id: s.group_id.map(|id| GroupId::from_slice(&id)),
        })
    }

    fn save(&self) -> Result<String> {
        self.save_filtered(self.group_id.as_ref(), None)
    }

    fn save_filtered(
        &self,
        group_id: Option<&GroupId>,
        allowed: Option<&HashSet<Vec<u8>>>,
    ) -> Result<String> {
        let storage = self
            .provider
            .storage()
            .values
            .read()
            .map_err(|_| anyhow!("Storage lock unavailable"))?
            .iter()
            .filter(|(k, _)| allowed.is_none_or(|keys| keys.contains(*k)))
            .map(|(k, v)| (k.clone(), v.clone()))
            .collect();
        let s = Snapshot {
            version: SNAPSHOT_VERSION,
            signer: serde_json::from_slice(&Zeroizing::new(serde_json::to_vec(&self.signer)?))?,
            credential: self.credential.clone(),
            group_id: group_id.map(|id| id.as_slice().to_vec()),
            storage,
        };
        let bytes = Zeroizing::new(serde_json::to_vec(&s)?);
        Ok(B64.encode(&bytes))
    }

    fn group(&self) -> Result<MlsGroup> {
        let id = self
            .group_id
            .as_ref()
            .context("Device snapshot has no group")?;
        MlsGroup::load(self.provider.storage(), id)
            .map_err(|_| anyhow!("MLS group state load failed"))?
            .context("MLS group state missing")
    }
}

fn validate_credential(credential: &Credential, signature_key: &[u8]) -> Result<()> {
    let basic = BasicCredential::try_from(credential.clone())
        .map_err(|_| anyhow!("Unsupported MLS credential"))?;
    ensure!(
        signature_key.len() == 32 && basic.identity() == signature_key,
        "MLS credential is not bound to its Ed25519 key"
    );
    Ok(())
}

fn generate_identity() -> Result<Value> {
    let signing_key = SigningKey::generate(&mut OsRng);
    let public_key = signing_key.verifying_key().to_bytes();
    let signer = SignatureKeyPair::from_raw(
        SUITE.signature_algorithm(),
        signing_key.to_bytes().to_vec(),
        public_key.to_vec(),
    );
    let provider = OpenMlsRustCrypto::default();
    signer
        .store(provider.storage())
        .map_err(|_| anyhow!("Signing key storage failed"))?;
    let credential = CredentialWithKey {
        credential: BasicCredential::new(public_key.to_vec()).into(),
        signature_key: public_key.to_vec().into(),
    };
    let device = Device {
        provider,
        signer,
        credential,
        group_id: None,
    };
    let key_package = new_key_package(&device)?;
    Ok(
        json!({"identity": device.save()?, "key_package": B64.encode(key_package), "public_key": B64.encode(public_key)}),
    )
}

fn new_key_package(device: &Device) -> Result<Vec<u8>> {
    let package = KeyPackage::builder()
        .build(
            SUITE,
            &device.provider,
            &device.signer,
            device.credential.clone(),
        )
        .map_err(|_| anyhow!("MLS KeyPackage generation failed"))?;
    Ok(package.key_package().tls_serialize_detached()?)
}

fn fresh_key_package(identity: &str) -> Result<Value> {
    let device = Device::load(identity)?;
    ensure!(device.group_id.is_none(), "Expected an identity snapshot");
    let key_package = new_key_package(&device)?;
    Ok(
        json!({"identity": device.save()?, "key_package": B64.encode(key_package), "public_key": B64.encode(device.signer.to_public_vec())}),
    )
}

fn derive_private_room_keys(password: &str, room_salt: &[u8]) -> Result<Value> {
    ensure!(
        (16..=64).contains(&room_salt.len()),
        "Room salt must contain 16 to 64 bytes"
    );
    ensure!(
        !password.is_empty() && password.len() <= 1024,
        "Invalid password length"
    );
    // 64 MiB / three passes / one lane, with HKDF labels separating purposes.
    let params =
        Params::new(65_536, 3, 1, Some(32)).map_err(|_| anyhow!("Argon2 configuration failed"))?;
    let mut master = Zeroizing::new([0u8; 32]);
    Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
        .hash_password_into(password.as_bytes(), room_salt, &mut *master)
        .map_err(|_| anyhow!("Password derivation failed"))?;
    let hkdf = Hkdf::<Sha256>::new(Some(b"veil/private-room/v1"), &*master);
    let mut auth = Zeroizing::new([0u8; 32]);
    let mut secret = Zeroizing::new([0u8; 32]);
    hkdf.expand(b"auth-key", &mut *auth)
        .map_err(|_| anyhow!("Authentication derivation failed"))?;
    hkdf.expand(b"room-secret-key", &mut *secret)
        .map_err(|_| anyhow!("Room derivation failed"))?;
    Ok(
        json!({"auth_key": B64.encode(auth.as_slice()), "room_secret_key": B64.encode(secret.as_slice()), "verifier": hex::encode(Sha256::digest(auth.as_slice()))}),
    )
}

fn create_config() -> MlsGroupCreateConfig {
    MlsGroupCreateConfig::builder()
        .ciphersuite(SUITE)
        .use_ratchet_tree_extension(true)
        .wire_format_policy(PURE_CIPHERTEXT_WIRE_FORMAT_POLICY)
        .max_past_epochs(0)
        .sender_ratchet_configuration(SenderRatchetConfiguration::new(32, 1000))
        .build()
}

fn join_config() -> MlsGroupJoinConfig {
    MlsGroupJoinConfig::builder()
        .use_ratchet_tree_extension(true)
        .wire_format_policy(PURE_CIPHERTEXT_WIRE_FORMAT_POLICY)
        .max_past_epochs(0)
        .sender_ratchet_configuration(SenderRatchetConfiguration::new(32, 1000))
        .build()
}

fn group_info(device: &Device, group: &MlsGroup) -> Result<String> {
    let info = group
        .export_group_info(device.provider.crypto(), &device.signer, true)
        .map_err(|_| anyhow!("MLS GroupInfo export failed"))?;
    Ok(B64.encode(info.tls_serialize_detached()?))
}

fn group_id(group: &MlsGroup) -> Result<&str> {
    std::str::from_utf8(group.group_id().as_slice()).context("Invalid room group identifier")
}

fn create_mls_group(identity: &str, room_id: &str) -> Result<Value> {
    uuid::Uuid::parse_str(room_id).context("Invalid room UUID")?;
    let mut device = Device::load(identity)?;
    ensure!(device.group_id.is_none(), "Expected an identity snapshot");
    let group = MlsGroup::new_with_group_id(
        &device.provider,
        &device.signer,
        &create_config(),
        GroupId::from_slice(room_id.as_bytes()),
        device.credential.clone(),
    )
    .map_err(|_| anyhow!("MLS group creation failed"))?;
    device.group_id = Some(group.group_id().clone());
    Ok(
        json!({"group_state": device.save()?, "group_info": group_info(&device, &group)?, "identity": identity, "group_id": room_id}),
    )
}

fn encrypt_message(group_state: &str, plaintext: &str) -> Result<Value> {
    ensure!(
        !plaintext.is_empty() && plaintext.len() <= MAX_MESSAGE_BYTES,
        "Invalid message length"
    );
    let device = Device::load(group_state)?;
    let mut group = device.group()?;
    let message = group
        .create_message(&device.provider, &device.signer, plaintext.as_bytes())
        .map_err(|_| anyhow!("MLS message encryption failed"))?;
    Ok(
        json!({"group_state": device.save()?, "ciphertext": B64.encode(message.tls_serialize_detached()?)}),
    )
}

fn decrypt_message(group_state: &str, ciphertext: &[u8]) -> Result<Value> {
    let device = Device::load(group_state)?;
    let mut group = device.group()?;
    let message = MlsMessageIn::tls_deserialize_exact(ciphertext)
        .context("Invalid MLS message encoding")?
        .try_into_protocol_message()
        .map_err(|_| anyhow!("Expected MLS protocol message"))?;
    let processed = group
        .process_message(&device.provider, message)
        .map_err(|_| anyhow!("MLS message authentication or epoch validation failed"))?;
    let sender = sender_key(&group, processed.sender(), processed.credential())?;
    match processed.into_content() {
        ProcessedMessageContent::ApplicationMessage(app) => {
            let bytes = Zeroizing::new(app.into_bytes());
            ensure!(
                bytes.len() <= MAX_MESSAGE_BYTES,
                "Message exceeds size limit"
            );
            let plaintext = std::str::from_utf8(&bytes).context("Message is not UTF-8")?;
            Ok(
                json!({"group_state": device.save()?, "plaintext": plaintext, "sender": B64.encode(sender)}),
            )
        }
        _ => bail!("Expected MLS application message"),
    }
}

fn sender_key(group: &MlsGroup, sender: &Sender, credential: &Credential) -> Result<Vec<u8>> {
    let Sender::Member(index) = sender else {
        bail!("Expected authenticated MLS member")
    };
    let member = group.member_at(*index).context("Unknown MLS sender")?;
    ensure!(
        &member.credential == credential,
        "MLS sender credential mismatch"
    );
    validate_credential(credential, &member.signature_key)?;
    Ok(member.signature_key)
}

fn add_member(
    group_state: &str,
    key_package: &[u8],
    expected_member: Option<&str>,
) -> Result<Value> {
    let device = Device::load(group_state)?;
    let mut group = device.group()?;
    let package = KeyPackageIn::tls_deserialize_exact(key_package)
        .context("Invalid MLS KeyPackage encoding")?
        .validate(device.provider.crypto(), ProtocolVersion::Mls10)
        .map_err(|_| anyhow!("Invalid or expired MLS KeyPackage"))?;
    validate_credential(
        package.leaf_node().credential(),
        package.leaf_node().signature_key().as_slice(),
    )?;
    if let Some(expected) = expected_member {
        ensure!(
            package.leaf_node().signature_key().as_slice() == decode(expected, 32)?,
            "MLS KeyPackage does not belong to the expected joining identity"
        );
    }
    let replacements: Vec<LeafNodeIndex> = group
        .members()
        .filter(|member| member.signature_key == package.leaf_node().signature_key().as_slice())
        .map(|member| member.index)
        .collect();
    ensure!(
        !replacements.contains(&group.own_leaf_index()),
        "Cannot replace the coordinator identity"
    );
    ensure!(
        group.members().count() - replacements.len() < 100,
        "MVP room member limit reached"
    );
    let bundle = group
        .commit_builder()
        .propose_removals(replacements)
        .propose_adds([package])
        .load_psks(device.provider.storage())
        .map_err(|_| anyhow!("MLS admission PSK load failed"))?
        .build(
            device.provider.rand(),
            device.provider.crypto(),
            &device.signer,
            |_| true,
        )
        .map_err(|_| anyhow!("MLS member admission failed"))?
        .stage_commit(&device.provider)
        .map_err(|_| anyhow!("MLS admission staging failed"))?;
    let welcome = bundle
        .to_welcome_msg()
        .context("MLS admission Welcome missing")?;
    let commit = bundle.into_commit();
    group
        .merge_pending_commit(&device.provider)
        .map_err(|_| anyhow!("MLS admission commit merge failed"))?;
    Ok(
        json!({"group_state": device.save()?, "commit": B64.encode(commit.tls_serialize_detached()?), "welcome": B64.encode(welcome.tls_serialize_detached()?), "group_info": group_info(&device, &group)?, "group_id": group_id(&group)?}),
    )
}

fn join_group(identity: &str, welcome: &[u8]) -> Result<Value> {
    let mut device = Device::load(identity)?;
    ensure!(device.group_id.is_none(), "Expected an identity snapshot");
    let identity_keys: HashSet<Vec<u8>> = device
        .provider
        .storage()
        .values
        .read()
        .map_err(|_| anyhow!("Storage lock unavailable"))?
        .keys()
        .cloned()
        .collect();
    let MlsMessageBodyIn::Welcome(welcome) = MlsMessageIn::tls_deserialize_exact(welcome)
        .context("Invalid MLS Welcome encoding")?
        .extract()
    else {
        bail!("Expected MLS Welcome")
    };
    let group = StagedWelcome::new_from_welcome(&device.provider, &join_config(), welcome, None)
        .map_err(|_| anyhow!("MLS Welcome validation failed"))?
        .into_group(&device.provider)
        .map_err(|_| anyhow!("MLS Welcome group creation failed"))?;
    for member in group.members() {
        validate_credential(&member.credential, &member.signature_key)?;
    }
    // KeyPackage private material has now been consumed. Save that fact in the
    // global identity too, so a stale Welcome cannot resurrect a used package.
    // Keep only pre-existing identity/provider keys in the global identity. MLS
    // group secrets must not be copied into a second, unratcheted snapshot.
    let identity = device.save_filtered(None, Some(&identity_keys))?;
    device.group_id = Some(group.group_id().clone());
    Ok(
        json!({"group_state": device.save()?, "identity": identity, "group_info": group_info(&device, &group)?, "group_id": group_id(&group)?}),
    )
}

fn process_commit(
    group_state: &str,
    commit: &[u8],
    expected_sender: Option<&str>,
) -> Result<Value> {
    let device = Device::load(group_state)?;
    let mut group = device.group()?;
    let message = MlsMessageIn::tls_deserialize_exact(commit)
        .context("Invalid MLS commit encoding")?
        .try_into_protocol_message()
        .map_err(|_| anyhow!("Expected MLS protocol message"))?;
    let processed = group
        .process_message(&device.provider, message)
        .map_err(|_| anyhow!("MLS commit authentication or epoch validation failed"))?;
    let sender = sender_key(&group, processed.sender(), processed.credential())?;
    if let Some(expected) = expected_sender {
        ensure!(
            sender == decode(expected, 32)?,
            "MLS commit sender is not the pinned coordinator"
        );
    }
    match processed.into_content() {
        ProcessedMessageContent::StagedCommitMessage(commit) => {
            let removed = commit.self_removed();
            group
                .merge_staged_commit(&device.provider, *commit)
                .map_err(|_| anyhow!("MLS commit merge failed"))?;
            for member in group.members() {
                validate_credential(&member.credential, &member.signature_key)?;
            }
            if removed {
                return Ok(
                    json!({"group_state": device.save()?, "removed": true, "group_id": group_id(&group)?, "sender": B64.encode(sender)}),
                );
            }
            Ok(
                json!({"group_state": device.save()?, "group_info": group_info(&device, &group)?, "group_id": group_id(&group)?, "sender": B64.encode(sender)}),
            )
        }
        _ => bail!("Expected MLS commit"),
    }
}

fn update_group(group_state: &str) -> Result<Value> {
    let device = Device::load(group_state)?;
    let mut group = device.group()?;
    let commit = group
        .self_update(
            &device.provider,
            &device.signer,
            LeafNodeParameters::default(),
        )
        .map_err(|_| anyhow!("MLS self update failed"))?
        .into_commit();
    group
        .merge_pending_commit(&device.provider)
        .map_err(|_| anyhow!("MLS self update merge failed"))?;
    Ok(
        json!({"group_state": device.save()?, "commit": B64.encode(commit.tls_serialize_detached()?), "group_info": group_info(&device, &group)?, "group_id": group_id(&group)?}),
    )
}

fn remove_member(group_state: &str, member_key: &str) -> Result<Value> {
    let device = Device::load(group_state)?;
    let mut group = device.group()?;
    let target = decode(member_key, 32)?;
    ensure!(target.len() == 32, "Invalid member key");
    let removals: Vec<LeafNodeIndex> = group
        .members()
        .filter(|member| member.signature_key == target)
        .map(|member| member.index)
        .collect();
    ensure!(!removals.is_empty(), "Member is not in the MLS group");
    ensure!(
        !removals.contains(&group.own_leaf_index()),
        "The coordinator cannot remove itself"
    );
    let (commit, _, _) = group
        .remove_members(&device.provider, &device.signer, &removals)
        .map_err(|_| anyhow!("MLS member removal failed"))?;
    group
        .merge_pending_commit(&device.provider)
        .map_err(|_| anyhow!("MLS removal commit merge failed"))?;
    Ok(
        json!({"group_state": device.save()?, "commit": B64.encode(commit.tls_serialize_detached()?), "group_info": group_info(&device, &group)?, "group_id": group_id(&group)?}),
    )
}

fn members(group_state: &str) -> Result<Value> {
    let device = Device::load(group_state)?;
    let group = device.group()?;
    let members: Vec<String> = group
        .members()
        .map(|member| B64.encode(member.signature_key))
        .collect();
    Ok(
        json!({"members": members, "own_key": B64.encode(device.signer.to_public_vec()), "epoch": group.epoch().as_u64(), "group_id": group_id(&group)?}),
    )
}

fn seal(key: &[u8], plaintext: &[u8], aad: &str) -> Result<Value> {
    ensure!(
        key.len() == 32 && aad.len() <= 1024,
        "Invalid AEAD parameters"
    );
    let key = Zeroizing::new(key.to_vec());
    let cipher = ChaCha20Poly1305::new_from_slice(&key).map_err(|_| anyhow!("Invalid AEAD key"))?;
    let mut nonce = [0; 12];
    OsRng.fill_bytes(&mut nonce);
    let encrypted = cipher
        .encrypt(
            Nonce::from_slice(&nonce),
            Payload {
                msg: plaintext,
                aad: aad.as_bytes(),
            },
        )
        .map_err(|_| anyhow!("Room envelope encryption failed"))?;
    let mut envelope = nonce.to_vec();
    envelope.extend(encrypted);
    Ok(json!({"ciphertext": B64.encode(envelope)}))
}

fn open(key: &[u8], ciphertext: &[u8], aad: &str) -> Result<Value> {
    ensure!(
        key.len() == 32 && ciphertext.len() >= 28 && aad.len() <= 1024,
        "Invalid AEAD parameters"
    );
    let key = Zeroizing::new(key.to_vec());
    let cipher = ChaCha20Poly1305::new_from_slice(&key).map_err(|_| anyhow!("Invalid AEAD key"))?;
    let plaintext = Zeroizing::new(
        cipher
            .decrypt(
                Nonce::from_slice(&ciphertext[..12]),
                Payload {
                    msg: &ciphertext[12..],
                    aad: aad.as_bytes(),
                },
            )
            .map_err(|_| anyhow!("Incorrect password or tampered room envelope"))?,
    );
    Ok(json!({"plaintext": B64.encode(&plaintext)}))
}

fn encrypt_file(plaintext: &[u8], aad: &str) -> Result<Value> {
    ensure!(!plaintext.is_empty() && aad.len() <= 1024, "Invalid file encryption parameters");
    let mut key = Zeroizing::new([0u8; 32]);
    OsRng.fill_bytes(&mut *key);
    let cipher = ChaCha20Poly1305::new_from_slice(&*key).map_err(|_| anyhow!("Invalid AEAD key"))?;
    let mut nonce = [0u8; 12];
    OsRng.fill_bytes(&mut nonce);
    let encrypted = cipher
        .encrypt(
            Nonce::from_slice(&nonce),
            Payload {
                msg: plaintext,
                aad: aad.as_bytes(),
            },
        )
        .map_err(|_| anyhow!("File encryption failed"))?;
    let mut envelope = Vec::with_capacity(12 + encrypted.len());
    envelope.extend_from_slice(&nonce);
    envelope.extend_from_slice(&encrypted);
    let digest = hex::encode(Sha256::digest(&envelope));
    Ok(json!({
        "key": B64.encode(key.as_slice()),
        "ciphertext": B64.encode(&envelope),
        "sha256": digest,
        "size": plaintext.len(),
    }))
}

fn decrypt_file(
    key: &[u8],
    ciphertext: &[u8],
    aad: &str,
    expected_sha256: Option<&str>,
) -> Result<Value> {
    ensure!(
        key.len() == 32 && ciphertext.len() >= 28 && aad.len() <= 1024,
        "Invalid file decryption parameters"
    );
    if let Some(expected) = expected_sha256 {
        let actual = hex::encode(Sha256::digest(ciphertext));
        ensure!(actual == expected, "Encrypted file digest mismatch");
    }
    let key = Zeroizing::new(key.to_vec());
    let cipher = ChaCha20Poly1305::new_from_slice(&key).map_err(|_| anyhow!("Invalid AEAD key"))?;
    let plaintext = Zeroizing::new(
        cipher
            .decrypt(
                Nonce::from_slice(&ciphertext[..12]),
                Payload {
                    msg: &ciphertext[12..],
                    aad: aad.as_bytes(),
                },
            )
            .map_err(|_| anyhow!("File decryption failed or tampered"))?,
    );
    Ok(json!({"plaintext": B64.encode(&plaintext)}))
}

#[cfg(test)]
mod tests;
