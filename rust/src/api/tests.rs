use super::*;

fn s(v: &Value, key: &str) -> String {
    v[key].as_str().unwrap().to_owned()
}
fn b(v: &Value, key: &str) -> Vec<u8> {
    B64.decode(s(v, key)).unwrap()
}

#[test]
fn group_round_trip_replay_rotation_and_third_member() -> Result<()> {
    let alice = generate_identity()?;
    let bob = generate_identity()?;
    let charlie = generate_identity()?;
    let room = "c50a06bf-f489-4d23-b1a9-4b0bdfdc22d4";
    let initial = create_mls_group(&s(&alice, "identity"), room)?;
    assert!(add_member(
        &s(&initial, "group_state"),
        &b(&bob, "key_package"),
        Some(&s(&charlie, "public_key"))
    )
    .is_err());
    let admission = add_member(
        &s(&initial, "group_state"),
        &b(&bob, "key_package"),
        Some(&s(&bob, "public_key")),
    )?;
    let joined = join_group(&s(&bob, "identity"), &b(&admission, "welcome"))?;
    assert_eq!(joined["group_id"], room);
    assert_eq!(
        members(&s(&joined, "group_state"))?["members"]
            .as_array()
            .unwrap()
            .len(),
        2
    );
    let global_identity = Device::load(&s(&joined, "identity"))?;
    assert!(MlsGroup::load(
        global_identity.provider.storage(),
        &GroupId::from_slice(room.as_bytes())
    )?
    .is_none());

    let text = r#"{"id":"m1","nickname":"Alice","text":"hello 🔐","timestamp":42}"#;
    let sent = encrypt_message(&s(&admission, "group_state"), text)?;
    let received = decrypt_message(&s(&joined, "group_state"), &b(&sent, "ciphertext"))?;
    assert_eq!(received["plaintext"], text);
    assert_eq!(received["sender"], alice["public_key"]);
    assert!(decrypt_message(&s(&received, "group_state"), &b(&sent, "ciphertext")).is_err());

    let mut tampered = b(&sent, "ciphertext");
    *tampered.last_mut().unwrap() ^= 1;
    assert!(decrypt_message(&s(&received, "group_state"), &tampered).is_err());

    let rotated = update_group(&s(&sent, "group_state"))?;
    assert!(process_commit(
        &s(&received, "group_state"),
        &b(&rotated, "commit"),
        Some(&s(&bob, "public_key"))
    )
    .is_err());
    let bob_rotated = process_commit(
        &s(&received, "group_state"),
        &b(&rotated, "commit"),
        Some(&s(&alice, "public_key")),
    )?;
    let addition = add_member(
        &s(&rotated, "group_state"),
        &b(&charlie, "key_package"),
        Some(&s(&charlie, "public_key")),
    )?;
    let bob_updated = process_commit(
        &s(&bob_rotated, "group_state"),
        &b(&addition, "commit"),
        Some(&s(&alice, "public_key")),
    )?;
    let charlie_joined = join_group(&s(&charlie, "identity"), &b(&addition, "welcome"))?;
    let charlie_sent = encrypt_message(&s(&charlie_joined, "group_state"), "fresh epoch")?;
    assert_eq!(
        decrypt_message(
            &s(&addition, "group_state"),
            &b(&charlie_sent, "ciphertext")
        )?["plaintext"],
        "fresh epoch"
    );
    assert_eq!(
        decrypt_message(
            &s(&bob_updated, "group_state"),
            &b(&charlie_sent, "ciphertext")
        )?["sender"],
        charlie["public_key"]
    );
    // A newly admitted member cannot decrypt messages from before admission.
    assert!(decrypt_message(&s(&charlie_joined, "group_state"), &b(&sent, "ciphertext")).is_err());
    // Consumed KeyPackage private state is absent from the saved global identity.
    assert!(join_group(&s(&joined, "identity"), &b(&admission, "welcome")).is_err());

    // Lost Realtime epochs are recovered by replacing the existing leaf with
    // a fresh KeyPackage in one commit; identities do not accumulate duplicates.
    let bob_rejoin = fresh_key_package(&s(&joined, "identity"))?;
    let replacement = add_member(
        &s(&addition, "group_state"),
        &b(&bob_rejoin, "key_package"),
        Some(&s(&bob, "public_key")),
    )?;
    let bob_rejoined = join_group(&s(&bob_rejoin, "identity"), &b(&replacement, "welcome"))?;
    assert_eq!(
        members(&s(&bob_rejoined, "group_state"))?["members"]
            .as_array()
            .unwrap()
            .len(),
        3
    );
    let after_rejoin = encrypt_message(&s(&replacement, "group_state"), "recovered")?;
    assert_eq!(
        decrypt_message(
            &s(&bob_rejoined, "group_state"),
            &b(&after_rejoin, "ciphertext")
        )?["plaintext"],
        "recovered"
    );
    Ok(())
}

#[test]
fn password_key_separation_and_authenticated_room_envelopes() -> Result<()> {
    let salt = [7; 16];
    let keys = derive_private_room_keys("a long unique room password", &salt)?;
    let again = derive_private_room_keys("a long unique room password", &salt)?;
    assert_eq!(keys, again);
    assert_ne!(keys["auth_key"], keys["room_secret_key"]);
    let encrypted = seal(
        &b(&keys, "room_secret_key"),
        b"secret room name",
        "room:uuid:metadata:v1",
    )?;
    assert_eq!(
        b(
            &open(
                &b(&keys, "room_secret_key"),
                &b(&encrypted, "ciphertext"),
                "room:uuid:metadata:v1"
            )?,
            "plaintext"
        ),
        b"secret room name"
    );
    assert!(open(
        &b(&keys, "auth_key"),
        &b(&encrypted, "ciphertext"),
        "room:uuid:metadata:v1"
    )
    .is_err());
    assert!(open(
        &b(&keys, "room_secret_key"),
        &b(&encrypted, "ciphertext"),
        "room:other:metadata:v1"
    )
    .is_err());
    let wrong = derive_private_room_keys("a different room password", &salt)?;
    assert!(open(
        &b(&wrong, "room_secret_key"),
        &b(&encrypted, "ciphertext"),
        "room:uuid:metadata:v1"
    )
    .is_err());
    Ok(())
}

#[test]
fn bridge_round_trip_and_input_validation() -> Result<()> {
    let identity: Value =
        serde_json::from_str(&crypto_call(r#"{"op":"generate_identity"}"#.into())?)?;
    assert_eq!(b(&identity, "public_key").len(), 32);
    assert!(crypto_call(r#"{"op":"random_bytes","length":999999}"#.into()).is_err());
    assert!(crypto_call(r#"{"op":"open","key":"?","ciphertext":"","aad":""}"#.into()).is_err());
    assert!(derive_private_room_keys("x", &[0; 8]).is_err());
    assert!(create_mls_group(&s(&identity, "identity"), "not-a-uuid").is_err());
    let signed = dispatch(
        &json!({"op":"sign", "identity":identity["identity"], "message":B64.encode(b"admission:room:epoch:1")}),
    )?;
    assert_eq!(
        dispatch(
            &json!({"op":"verify", "public_key":identity["public_key"], "message":B64.encode(b"admission:room:epoch:1"), "signature":signed["signature"]})
        )?["valid"],
        true
    );
    assert_eq!(
        dispatch(
            &json!({"op":"verify", "public_key":identity["public_key"], "message":B64.encode(b"admission:other:epoch:1"), "signature":signed["signature"]})
        )?["valid"],
        false
    );
    Ok(())
}

#[test]
fn removal_revokes_future_messages_without_removing_other_members() -> Result<()> {
    let alice = generate_identity()?;
    let bob = generate_identity()?;
    let charlie = generate_identity()?;
    let initial = create_mls_group(
        &s(&alice, "identity"),
        "c50a06bf-f489-4d23-b1a9-4b0bdfdc22d4",
    )?;
    let admission = add_member(
        &s(&initial, "group_state"),
        &b(&bob, "key_package"),
        Some(&s(&bob, "public_key")),
    )?;
    let bob_joined = join_group(&s(&bob, "identity"), &b(&admission, "welcome"))?;
    let addition = add_member(
        &s(&admission, "group_state"),
        &b(&charlie, "key_package"),
        Some(&s(&charlie, "public_key")),
    )?;
    let bob_updated = process_commit(
        &s(&bob_joined, "group_state"),
        &b(&addition, "commit"),
        Some(&s(&alice, "public_key")),
    )?;
    let charlie_joined = join_group(&s(&charlie, "identity"), &b(&addition, "welcome"))?;
    assert!(remove_member(&s(&addition, "group_state"), &s(&alice, "public_key")).is_err());
    let removal = remove_member(&s(&addition, "group_state"), &s(&bob, "public_key"))?;
    let revoked = process_commit(
        &s(&bob_updated, "group_state"),
        &b(&removal, "commit"),
        Some(&s(&alice, "public_key")),
    )?;
    assert_eq!(revoked["removed"], true);
    assert!(encrypt_message(&s(&revoked, "group_state"), "forbidden").is_err());
    let charlie_updated = process_commit(
        &s(&charlie_joined, "group_state"),
        &b(&removal, "commit"),
        Some(&s(&alice, "public_key")),
    )?;
    let sent = encrypt_message(&s(&removal, "group_state"), "after removal")?;
    assert!(decrypt_message(&s(&bob_updated, "group_state"), &b(&sent, "ciphertext")).is_err());
    assert!(decrypt_message(&s(&revoked, "group_state"), &b(&sent, "ciphertext")).is_err());
    assert_eq!(
        decrypt_message(&s(&charlie_updated, "group_state"), &b(&sent, "ciphertext"))?["plaintext"],
        "after removal"
    );
    assert_eq!(
        members(&s(&removal, "group_state"))?["members"]
            .as_array()
            .unwrap()
            .len(),
        2
    );
    Ok(())
}

#[test]
fn encrypted_file_roundtrip_and_tamper_rejection() -> Result<()> {
    let payload = b"confidential binary attachment bytes";
    let aad = "veil-file-v1:conv-1:file-1";
    let enc = encrypt_file(payload, aad)?;
    let key = b(&enc, "key");
    let ct = b(&enc, "ciphertext");
    let digest = s(&enc, "sha256");
    let dec = decrypt_file(&key, &ct, aad, Some(&digest))?;
    assert_eq!(b(&dec, "plaintext"), payload);
    assert!(decrypt_file(&key, &ct, "veil-file-v1:conv-2:file-1", Some(&digest)).is_err());
    assert!(decrypt_file(&key, &ct, aad, Some("0000")).is_err());
    let mut tampered = ct.clone();
    tampered[15] ^= 0xff;
    assert!(decrypt_file(&key, &tampered, aad, None).is_err());
    Ok(())
}
