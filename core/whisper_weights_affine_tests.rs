use super::*;

type FixtureTensors = BTreeMap<String, (String, Vec<usize>)>;

pub(crate) fn fixture(
    bits: usize,
    group_size: usize,
) -> (serde_json::Value, WhisperArchitecture, FixtureTensors) {
    let config = serde_json::json!({
        "n_mels":80,"n_audio_ctx":1500,"n_audio_state":128,"n_audio_head":2,"n_audio_layer":1,
        "n_vocab":4,"n_text_ctx":32,"n_text_state":128,"n_text_head":2,"n_text_layer":1,
        "quantization":{"bits":bits,"group_size":group_size}
    });
    let arch = parse_whisper_config(&config.to_string(), "affine fixture").unwrap();
    let mut tensors = BTreeMap::new();
    for (name, shape) in expected_whisper_tensor_shapes(arch).unwrap() {
        if affine_weight_role(&name).is_some() {
            let (weight, groups) = arch
                .quantization
                .unwrap()
                .packed_shapes(shape[0], shape[1])
                .unwrap();
            tensors.insert(
                affine_companion(&name, "scales"),
                ("F16".into(), groups.clone()),
            );
            tensors.insert(affine_companion(&name, "biases"), ("F16".into(), groups));
            tensors.insert(name, ("U32".into(), weight));
        } else {
            tensors.insert(name, ("F16".into(), shape));
        }
    }
    (config, arch, tensors)
}

pub(crate) fn write_weights(path: &Path, tensors: &BTreeMap<String, (String, Vec<usize>)>) {
    let mut header = serde_json::Map::new();
    let mut offset = 0_usize;
    for (name, (dtype, shape)) in tensors {
        let size = if dtype == "U32" || dtype == "F32" {
            4
        } else {
            2
        };
        let end = offset + shape.iter().product::<usize>() * size;
        header.insert(
            name.clone(),
            serde_json::json!({"dtype":dtype,"shape":shape,"data_offsets":[offset,end]}),
        );
        offset = end;
    }
    let mut header = serde_json::to_vec(&header).unwrap();
    header.resize(header.len().next_multiple_of(8), b' ');
    let mut bytes = (header.len() as u64).to_le_bytes().to_vec();
    bytes.extend(header);
    bytes.resize(bytes.len() + offset, 0);
    fs::write(path, bytes).unwrap();
}

pub(crate) fn write_bundle(root: &Path, bits: usize, group: usize) -> WhisperArchitecture {
    let (config, arch, tensors) = fixture(bits, group);
    fs::write(root.join("config.json"), config.to_string()).unwrap();
    fs::write(
        root.join("tokenizer.json"),
        include_str!("../tests/fixtures/whisper_tokenizer.json"),
    )
    .unwrap();
    write_weights(&root.join("weights.safetensors"), &tensors);
    arch
}

#[test]
fn complete_affine_bundles_accept_both_bits_all_groups_and_bfloat_companions() {
    for bits in [4, 8] {
        for group in [32, 64, 128] {
            for dtype in ["F16", "BF16"] {
                let temp = tempfile::tempdir().unwrap();
                let (config, arch, mut tensors) = fixture(bits, group);
                for (name, (kind, _)) in &mut tensors {
                    if is_affine_companion(name) {
                        *kind = dtype.into();
                    }
                }
                fs::write(temp.path().join("config.json"), config.to_string()).unwrap();
                let path = temp.path().join("weights.safetensors");
                write_weights(&path, &tensors);
                validate_whisper_weights_for_architecture(&path, arch).unwrap();
            }
        }
    }
}

#[test]
fn affine_bundle_refuses_missing_mixed_orphan_misshaped_and_wrong_dtype() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("weights.safetensors");
    for bits in [4, 8] {
        let (_, arch, tensors) = fixture(bits, 64);
        for suffix in ["scales", "biases"] {
            let mut missing = tensors.clone();
            missing.remove(&format!("decoder.token_embedding.{suffix}"));
            write_weights(&path, &missing);
            assert!(validate_whisper_weights_for_architecture(&path, arch).is_err());
        }
        for weight in [
            "decoder.token_embedding.weight",
            "encoder.blocks.0.attn.query.weight",
        ] {
            let mut mixed = tensors.clone();
            let shape = expected_whisper_tensor_shapes(arch).unwrap()[weight].clone();
            mixed.insert(weight.into(), ("F16".into(), shape));
            mixed.remove(&affine_companion(weight, "scales"));
            mixed.remove(&affine_companion(weight, "biases"));
            write_weights(&path, &mixed);
            assert!(
                validate_whisper_weights_for_architecture(&path, arch).is_err(),
                "mixed {weight}"
            );
        }
        for mutation in 0..4 {
            let mut broken = tensors.clone();
            match mutation {
                0 => {
                    broken.insert("encoder.conv1.scales".into(), ("F16".into(), vec![128, 2]));
                }
                1 => {
                    broken.get_mut("decoder.token_embedding.scales").unwrap().1 = vec![4, 1];
                }
                2 => {
                    broken.get_mut("decoder.token_embedding.weight").unwrap().0 = "F32".into();
                }
                _ => {
                    broken.get_mut("decoder.token_embedding.biases").unwrap().0 = "BF16".into();
                }
            }
            write_weights(&path, &broken);
            assert!(validate_whisper_weights_for_architecture(&path, arch).is_err());
        }
        write_weights(&path, &tensors);
        let undeclared = WhisperArchitecture {
            quantization: None,
            ..arch
        };
        assert!(validate_whisper_weights_for_architecture(&path, undeclared).is_err());
    }
}

#[test]
fn unknown_quantization_is_refused_and_bias_names_do_not_collide() {
    for invalid in [
        serde_json::json!({"bits":3,"group_size":64}),
        serde_json::json!({"bits":8,"group_size":16}),
        serde_json::json!({"bits":8,"group_size":64,"mode":"mxfp8"}),
    ] {
        let (mut config, _, _) = fixture(8, 64);
        config["quantization"] = invalid;
        assert!(parse_whisper_config(&config.to_string(), "unknown fixture").is_err());
    }
    assert_ne!(
        map_whisper_tensor_name("decoder.blocks.0.attn.query.bias"),
        map_whisper_tensor_name("decoder.blocks.0.attn.query.biases")
    );
}
