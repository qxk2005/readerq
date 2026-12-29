package ai.qiuyang.readerq

import android.content.Context
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import kotlin.math.abs

/**
 * Curated museum masterpiece plates matching the iOS `ReaderQNewspaperWidget.swift`
 * NYT Book Review engraving aesthetic. Used as instant fallback when an article
 * has no cover image or its remote thumbnail cannot be downloaded.
 */
data class MasterpiecePlate(
    val drawableRes: Int,
    val credit: String,
    val epigraph: String,
) {
    companion object {
        val ALL: List<MasterpiecePlate> = listOf(
            MasterpiecePlate(
                drawableRes = R.drawable.plate_hokusai_wave,
                credit = "葛饰北斋《神奈川冲浪里》· 约 1831",
                epigraph = "时代浪潮翻涌而起，唯有审慎的判断与远见如远方山岳般笃定。",
            ),
            MasterpiecePlate(
                drawableRes = R.drawable.plate_friedrich_wanderer,
                credit = "弗里德里希《雾海上的旅人》· 约 1818",
                epigraph = "伫立于群峰之巅俯瞰迷雾云海，独立的深思始终是穿透喧嚣的起点。",
            ),
            MasterpiecePlate(
                drawableRes = R.drawable.plate_monet_sunrise,
                credit = "克劳德·莫奈《印象·日出》· 1872",
                epigraph = "晨雾笼罩的港口之上，新范式的微光正在水面洒下第一缕碎金。",
            ),
            MasterpiecePlate(
                drawableRes = R.drawable.plate_seurat_grandejatte,
                credit = "乔治·修拉《大碗岛的星期天下午》· 1884",
                epigraph = "无数细微个体与精密规则彼此交织，共同构筑起现代协作的秩序。",
            ),
            MasterpiecePlate(
                drawableRes = R.drawable.plate_vermeer_milkmaid,
                credit = "约翰内斯·维米尔《倒牛奶的女仆》· 约 1658",
                epigraph = "晨光静静倾泻于案头，真正的技艺往往藏在日复一日的专注与打磨之中。",
            ),
            MasterpiecePlate(
                drawableRes = R.drawable.plate_vangogh_starrynight,
                credit = "文森特·梵高《星月夜》· 1889",
                epigraph = "深邃夜幕下流转的星云与灯火，映照着人类对未知边界不息的探索。",
            ),
            MasterpiecePlate(
                drawableRes = R.drawable.plate_vermeer_pearl,
                credit = "约翰内斯·维米尔《戴珍珠耳环的少女》· 约 1665",
                epigraph = "删繁就简之后的一点微光，往往比冗杂的表象更能直抵问题本质。",
            ),
            MasterpiecePlate(
                drawableRes = R.drawable.plate_monet_waterlilies,
                credit = "克劳德·莫奈《睡莲》· 1906",
                epigraph = "于信息洪流之外留出一方静谧池塘，让阅读重回从容深潜的节奏。",
            ),
        )

        fun select(item: NewspaperWidgetItem): MasterpiecePlate {
            val hay = "${item.title} ${item.summary.orEmpty()} ${item.siteName.orEmpty()}".lowercase()
            if (listOf("ai", "智能", "模型", "浪潮", "llm", "算力", "agent", "deepseek", "gpt")
                    .any { hay.contains(it) }
            ) {
                var hash = 0
                for (ch in item.id) {
                    hash = (hash * 31) + ch.code
                }
                return if (abs(hash) % 2 == 0) ALL[0] else ALL[5]
            }
            if (listOf("组织", "公司", "社会", "制度", "文明", "团队", "经济", "商业", "市场")
                    .any { hay.contains(it) }
            ) {
                return ALL[3]
            }
            if (listOf("思考", "批判", "哲学", "极简", "科学", "安全", "独立", "边界")
                    .any { hay.contains(it) }
            ) {
                return ALL[1]
            }
            if (listOf("工程", "代码", "设计", "构建", "写作", "软件")
                    .any { hay.contains(it) }
            ) {
                return ALL[4]
            }
            if (listOf("新", "未来", "突破", "趋势").any { hay.contains(it) }) {
                return ALL[2]
            }
            var hash = 0
            for (ch in item.id) {
                hash = (hash * 33) + ch.code
            }
            return ALL[abs(hash) % ALL.size]
        }
    }
}

/**
 * Exact 4-theme paper palette synchronized with ReaderQ's in-app theme (`light / sepia / zen / dark`),
 * mirroring iOS `NewspaperPalette.of(_:)`.
 */
data class NewspaperThemePalette(
    val themeId: String,
    val paperBgDrawableRes: Int,
    val paperBgColor: Int,
    val primaryInk: Int,
    val secondaryInk: Int,
    val mutedInk: Int,
    val ruleStrong: Int,
    val ruleFrameOuter: Int,
    val ruleFrameInner: Int,
    val ruleSubtle: Int,
    val accentInk: Int,
    val quoteTintBg: Int,
    val isDark: Boolean,
) {
    companion object {
        fun of(context: Context, rawTheme: String?): NewspaperThemePalette {
            val normalized = rawTheme?.trim()?.lowercase().orEmpty()
            val resolved = when {
                normalized == "sepia" || normalized == "zen" ||
                    normalized == "dark" || normalized == "light" -> normalized
                else -> {
                    val nightMode = context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK
                    if (nightMode == Configuration.UI_MODE_NIGHT_YES) "dark" else "light"
                }
            }
            return when (resolved) {
                "sepia" -> NewspaperThemePalette(
                    themeId = "sepia",
                    paperBgDrawableRes = R.drawable.widget_paper_bg_sepia,
                    paperBgColor = Color.parseColor("#F4ECD8"),
                    primaryInk = Color.parseColor("#2A2017"),
                    secondaryInk = Color.parseColor("#594838"),
                    mutedInk = Color.parseColor("#816E5A"),
                    ruleStrong = Color.parseColor("#DB2A2017"),
                    ruleFrameOuter = Color.parseColor("#A62A2017"),
                    ruleFrameInner = Color.parseColor("#732A2017"),
                    ruleSubtle = Color.parseColor("#302A2017"),
                    accentInk = Color.parseColor("#8C4A27"),
                    quoteTintBg = Color.parseColor("#A6E9DEC6"),
                    isDark = false,
                )
                "zen" -> NewspaperThemePalette(
                    themeId = "zen",
                    paperBgDrawableRes = R.drawable.widget_paper_bg_zen,
                    paperBgColor = Color.parseColor("#EEF3EC"),
                    primaryInk = Color.parseColor("#1B2821"),
                    secondaryInk = Color.parseColor("#45584D"),
                    mutedInk = Color.parseColor("#6D8075"),
                    ruleStrong = Color.parseColor("#D61B2821"),
                    ruleFrameOuter = Color.parseColor("#A61B2821"),
                    ruleFrameInner = Color.parseColor("#731B2821"),
                    ruleSubtle = Color.parseColor("#2E1B2821"),
                    accentInk = Color.parseColor("#2E6B4E"),
                    quoteTintBg = Color.parseColor("#ADDFE8DD"),
                    isDark = false,
                )
                "dark" -> NewspaperThemePalette(
                    themeId = "dark",
                    paperBgDrawableRes = R.drawable.widget_paper_bg_dark,
                    paperBgColor = Color.parseColor("#161615"),
                    primaryInk = Color.parseColor("#EFECE6"),
                    secondaryInk = Color.parseColor("#B7B2A8"),
                    mutedInk = Color.parseColor("#807C74"),
                    ruleStrong = Color.parseColor("#C7EFECE6"),
                    ruleFrameOuter = Color.parseColor("#99EFECE6"),
                    ruleFrameInner = Color.parseColor("#66EFECE6"),
                    ruleSubtle = Color.parseColor("#2BEFECE6"),
                    accentInk = Color.parseColor("#D4956A"),
                    quoteTintBg = Color.parseColor("#D9252523"),
                    isDark = true,
                )
                else -> NewspaperThemePalette(
                    themeId = "light",
                    paperBgDrawableRes = R.drawable.widget_paper_bg_light,
                    paperBgColor = Color.parseColor("#FAF8F4"),
                    primaryInk = Color.parseColor("#141413"),
                    secondaryInk = Color.parseColor("#4A4741"),
                    mutedInk = Color.parseColor("#767168"),
                    ruleStrong = Color.parseColor("#E0141413"),
                    ruleFrameOuter = Color.parseColor("#A6141413"),
                    ruleFrameInner = Color.parseColor("#73141413"),
                    ruleSubtle = Color.parseColor("#2E141413"),
                    accentInk = Color.parseColor("#8B3A2B"),
                    quoteTintBg = Color.parseColor("#A6EEEBE5"),
                    isDark = false,
                )
            }
        }
    }
}

/**
 * Generates a crisp razor-thin reading progress strip bitmap matching iOS `EditorialProgressStrip`.
 * Tiny footprint (~6 KB) keeps RemoteViews Binder transactions well below the 1 MB limit.
 */
fun createProgressStripBitmap(progress: Double, palette: NewspaperThemePalette): Bitmap {
    val width = 280
    val height = 6
    val bmp = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
    val canvas = Canvas(bmp)
    val bgPaint = Paint().apply { color = palette.ruleSubtle }
    val fgPaint = Paint().apply { color = palette.accentInk }
    canvas.drawRect(0f, 0f, width.toFloat(), height.toFloat(), bgPaint)
    val clamped = progress.coerceIn(0.0, 1.0)
    val fillW = (width * clamped).toFloat().coerceAtLeast(6f)
    canvas.drawRect(0f, 0f, fillW, height.toFloat(), fgPaint)
    return bmp
}
