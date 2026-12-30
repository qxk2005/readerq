#[cfg(any(target_os = "ios", target_os = "android"))]
fn main() {}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
fn resolve_default_db_path() -> std::path::PathBuf {
    let home = std::env::var("HOME").unwrap_or_else(|_| ".".to_string());
    #[cfg(target_os = "macos")]
    {
        let primary = std::path::PathBuf::from(&home)
            .join("Library/Application Support/ai.qiuyang.readerq/readerq_v2.db");
        if primary.exists() {
            return primary;
        }
        let sandbox = std::path::PathBuf::from(&home).join(
            "Library/Containers/ai.qiuyang.readerq/Data/Library/Application Support/ai.qiuyang.readerq/readerq_v2.db",
        );
        if sandbox.exists() {
            return sandbox;
        }
        return primary;
    }
    #[cfg(not(target_os = "macos"))]
    {
        std::path::PathBuf::from(&home).join(".local/share/readerq/readerq_v2.db")
    }
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
fn print_usage() {
    println!(
        "readerq-codex-daemon {}\n\
用法:\n\
  readerq-codex-daemon [选项]\n\n\
选项:\n\
  --db <路径>   指定 ReaderQ SQLite 数据库路径（也可用环境变量 READERQ_DB_PATH）\n\
  --probe       仅探测当前 Codex / 网关 / OSS 配置并输出 JSON 后退出\n\
  --version     输出版本号\n\
  --help        显示帮助信息",
        env!("CARGO_PKG_VERSION")
    );
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let args: Vec<String> = std::env::args().collect();
    let mut db_override: Option<std::path::PathBuf> = None;
    let mut probe_only = false;

    let mut idx = 1;
    while idx < args.len() {
        match args[idx].as_str() {
            "--help" | "-h" => {
                print_usage();
                return Ok(());
            }
            "--version" | "-V" => {
                println!("readerq-codex-daemon {}", env!("CARGO_PKG_VERSION"));
                return Ok(());
            }
            "--probe" => {
                probe_only = true;
            }
            "--db" => {
                if let Some(p) = args.get(idx + 1) {
                    db_override = Some(std::path::PathBuf::from(p));
                    idx += 1;
                } else {
                    return Err(anyhow::anyhow!("--db 参数缺少文件路径"));
                }
            }
            other => {
                if let Some(p) = other.strip_prefix("--db=") {
                    db_override = Some(std::path::PathBuf::from(p));
                } else {
                    return Err(anyhow::anyhow!("未知参数: {other}"));
                }
            }
        }
        idx += 1;
    }

    let db_path = db_override
        .or_else(|| {
            std::env::var("READERQ_DB_PATH")
                .ok()
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty())
                .map(std::path::PathBuf::from)
        })
        .unwrap_or_else(resolve_default_db_path);

    if !db_path.exists() {
        return Err(anyhow::anyhow!(
            "未找到 ReaderQ 数据库文件: {}（请先启动一次 ReaderQ 客户端完成初始化）",
            db_path.display()
        ));
    }

    if probe_only {
        let info = readerq_core::agent_codex::probe_codex_environment_ex(&db_path, false).await?;
        println!("{}", serde_json::to_string_pretty(&info)?);
        return Ok(());
    }

    readerq_core::agent_codex::run_standalone_codex_daemon(db_path).await
}
