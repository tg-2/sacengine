// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// What the game logic needs to know about the texts of the language files: their numbers of characters (speeches without a
// voice take as long as it takes to read them) and the names of creatures and wizards (they are in the messages of the game
// state, e.g. "Abraxus has surrendered."). All players of a game have to agree on them, but they can have the files of different
// languages, so these are the ones of the English data/local/lang_english.wad and langp3_english.wad (see also sounddurations.d).
// The tags are as in memory (reversed), 1101 texts and 86 names.

module referencetexts;

struct ReferenceLength{
	char[4] tag;
	int length; // (characters)
}
struct ReferenceName{
	char[4] tag;
	string name;
}

private alias L=ReferenceLength;
immutable ReferenceLength[] referenceLengths=[
	L("!NAL",28),L("!nur",8),L("!rtc",41),L("#lvl",8),L("+sbo",9),L("+tsc",17),L("+yek",23),L("+ziw",18),
	L("-yek",14),L("-ziw",22),L("0000",110),L("00kr",12),L("00wr",4),L("0100",76),L("01R@",22),L("01dl",20),
	L("01wr",5),L("0200",105),L("02R@",22),L("02wr",5),L("0300",36),L("03R@",22),L("03wr",8),L("0400",208),
	L("04wr",6),L("0_dg",6),L("0_ft",5),L("0_rt",4),L("0awc",8),L("0dwc",10),L("0ewc",7),L("0fwc",15),
	L("0gkr",8),L("0kps",10),L("0lwc",6),L("1000",159),L("10dl",15),L("10kr",8),L("10wr",5),L("1100",80),
	L("11dl",18),L("11wr",6),L("1200",77),L("12wr",6),L("1300",42),L("13wr",9),L("1400",123),L("14wr",5),
	L("1_dg",9),L("1_ft",8),L("1_qb",17),L("1_rt",6),L("1aac",12),L("1ats",18),L("1awc",6),L("1bse",9),
	L("1ccj",6),L("1cfs",4),L("1cis",9),L("1crp",15),L("1cts",7),L("1dlb",7),L("1dwc",7),L("1ewc",7),
	L("1fwc",7),L("1gej",7),L("1gis",5),L("1gkr",6),L("1gwj",6),L("1kps",10),L("1kuq",12),L("1lbv",4),
	L("1lwc",4),L("1mRF",39),L("1mcm",5),L("1mct",22),L("1mlp",9),L("1mus",7),L("1nfj",5),L("1nob",4),
	L("1ntb",6),L("1osm",18),L("1pls",11),L("1rac",15),L("1rae",5),L("1ram",13),L("1rcp",15),L("1shc",18),
	L("1sie",20),L("1src",5),L("1tac",4),L("1tcj",5),L("1tcp",4),L("1thc",26),L("1thp",5),L("1ths",3),
	L("1tla",5),L("1tsj",10),L("1tsm",17),L("1tts",4),L("1tuh",15),L("1tut",19),L("1typ",10),L("1vmp",12),
	L("1vrg",12),L("1wpc",11),L("1wpj",11),L("2000",113),L("20dl",18),L("20kr",11),L("20wr",4),L("2100",122),
	L("215M",39),L("215T",46),L("21dl",19),L("21wr",5),L("2200",103),L("22wr",8),L("2300",121),L("23wr",7),
	L("24wr",6),L("2_dg",4),L("2_ft",9),L("2_qb",21),L("2_rt",3),L("2ats",15),L("2awc",6),L("2bse",9),
	L("2ccj",6),L("2cfs",9),L("2cis",9),L("2crp",14),L("2cts",7),L("2dlb",7),L("2dwc",6),L("2ewc",6),
	L("2fwc",9),L("2gej",7),L("2gkr",8),L("2hcp",22),L("2kps",8),L("2lbv",4),L("2lwc",8),L("2mRF",43),
	L("2mcm",11),L("2mct",22),L("2mlp",9),L("2nfj",5),L("2nob",4),L("2ntb",5),L("2osm",15),L("2pls",11),
	L("2rac",11),L("2rae",5),L("2ram",13),L("2rcp",15),L("2sac",19),L("2sam",25),L("2shc",16),L("2sie",17),
	L("2tac",4),L("2tcj",5),L("2tcp",4),L("2thc",23),L("2thp",11),L("2tsm",15),L("2tts",4),L("2tut",20),
	L("2typ",10),L("2vmp",12),L("2vrg",12),L("3000",137),L("30dl",20),L("30kr",13),L("30wr",6),L("3100",137),
	L("31dl",22),L("31wr",11),L("3200",86),L("32wr",5),L("3300",181),L("33_m",11),L("33wr",5),L("34wr",6),
	L("3S_F",29),L("3S_P",150),L("3_dg",6),L("3_qb",23),L("3_rt",8),L("3ats",13),L("3ccj",6),L("3cis",9),
	L("3crp",11),L("3cts",7),L("3dlb",7),L("3gej",7),L("3gkr",9),L("3hcp",17),L("3kps",10),L("3lbv",4),
	L("3mcm",9),L("3mct",22),L("3mlp",9),L("3nfj",5),L("3nob",4),L("3ntb",10),L("3osm",16),L("3ram",13),
	L("3rcp",13),L("3sie",15),L("3tac",4),L("3tcj",5),L("3tsm",19),L("3tts",4),L("3tut",19),L("3typ",10),
	L("3vrg",12),L("4000",124),L("40dl",18),L("40kr",13),L("40wr",6),L("4100",149),L("41dl",18),L("41wr",6),
	L("4200",87),L("42wr",6),L("4300",43),L("43wr",6),L("44wr",7),L("4_dg",6),L("4_qb",13),L("4ats",15),
	L("4ccj",6),L("4crp",13),L("4gkr",12),L("4lbv",4),L("4mct",22),L("4nob",4),L("4ram",13),L("4rcp",12),
	L("4sie",16),L("4tac",4),L("4tcp",4),L("4tsm",17),L("4typ",10),L("5000",108),L("50dl",19),L("50kr",9),
	L("50wr",8),L("5100",145),L("51dl",19),L("51wr",8),L("5200",130),L("52wr",7),L("5300",123),L("53wr",8),
	L("54wr",6),L("5_dg",3),L("5_qb",18),L("5ats",12),L("5gkr",11),L("5lbv",10),L("5mct",22),L("5nob",4),
	L("5ram",13),L("5rcp",11),L("5tac",4),L("5tcp",4),L("5typ",10),L("6000",104),L("60dl",19),L("60kr",11),
	L("60wr",8),L("6100",91),L("61wr",8),L("6200",87),L("62wr",7),L("6300",48),L("63wr",6),L("64wr",7),
	L("652M",39),L("652T",46),L("65_m",9),L("6_dg",8),L("6_qb",14),L("6lbv",10),L("6mct",22),L("6nob",4),
	L("6rcp",18),L("6tac",4),L("6tcp",14),L("6typ",10),L("7000",124),L("70dl",22),L("70kr",9),L("70wr",5),
	L("7100",139),L("71wr",8),L("7200",75),L("72wr",5),L("7300",195),L("73wr",5),L("74wr",5),L("7_dg",6),
	L("7_qb",18),L("7lbv",10),L("7mct",22),L("7rcp",21),L("7tac",4),L("7tcp",4),L("8000",228),L("80dl",13),
	L("80kr",17),L("80wr",7),L("8100",130),L("81wr",11),L("8200",83),L("821M",39),L("821T",46),L("82_m",11),
	L("82wr",5),L("8300",72),L("83wr",10),L("84wr",8),L("8_qb",17),L("8erc",11),L("8lbv",10),L("8mct",22),
	L("8rcS",15),L("8rcg",11),L("8rcp",21),L("8tac",4),L("8tcp",4),L("9000",121),L("90dl",26),L("90wr",6),
	L("9100",47),L("91wr",6),L("9200",35),L("92wr",6),L("9300",95),L("93wr",5),L("94wr",6),L("9_qb",19),
	L("9rcp",13),L("9tcp",4),L("<tal",15),L(">tal",15),L("?OOB",47),L("?hsK",17),L("?led",35),L("?psK",7),
	L("?rcK",16),L("?rus",13),L("?vas",33),L("BM46",40),L("BM8G",44),L("CNYS",11),L("DHON",18),L("DMTM",49),
	L("DMTT",54),L("EHTH",7),L("GNAL",7),L("HRba",13),L("HSba",9),L("IHTM",47),L("IHTT",52),L("LPSK",4),
	L("M46P",110),L("M8GP",129),L("MAGJ",9),L("NfoW",7),L("ONGJ",17),L("RAMH",8),L("RHCD",44),L("RIPS",4),
	L("TOOB",11),L("UNEM",12),L("VSBO",7),L("_KO_",21),L("__ko",2),L("_auc",14),L("_aup",14),L("_bse",8),
	L("_ctc",14),L("_dog",12),L("_ega",3),L("_fmc",18),L("_pam",8),L("_puK",8),L("_ria",17),L("_ro_",2),
	L("_rre",5),L("_smT",9),L("_trp",13),L("_u2e",10),L("_xes",3),L("a2mF",23),L("a2mP",178),L("a_ac",5),
	L("a_qb",15),L("aaba",8),L("aasf",20),L("absh",4),L("acia",11),L("acol",8),L("aedC",17),L("aedS",13),
	L("ahcr",5),L("ahpf",17),L("alab",6),L("ales",16),L("am2p",13),L("amTG",9),L("amac",16),L("amag",29),
	L("amba",10),L("amuh",6),L("amyp",13),L("anam",19),L("anb@",12),L("arts",7),L("artt",17),L("at2p",4),
	L("atcp",7),L("auaj",14),L("augt",5),L("auts",14),L("auyp",14),L("aval",9),L("b2mF",26),L("b2mP",187),
	L("b_qb",4),L("babt",10),L("barg",7),L("batK",3),L("bgsm",10),L("big@",20),L("biga",29),L("bign",15),
	L("bobs",8),L("bolp",17),L("bpit",12),L("bpse",14),L("brif",8),L("bsac",8),L("bsba",9),L("bscp",8),
	L("bt2p",7),L("caba",3),L("cara",6),L("casj",15),L("cbab",6),L("cbig",39),L("ccas",7),L("cdab",18),
	L("ceb@",13),L("cen@",19),L("cena",7),L("cfba",3),L("cita",6),L("clbd",18),L("clov",7),L("clpr",28),
	L("clts",17),L("cnef",5),L("cnys",25),L("cpsK",5),L("cpud",29),L("craa",7),L("craf",9),L("crap",18),
	L("cras",18),L("crba",3),L("crpd",11),L("crpn",15),L("csbo",13),L("cseK",6),L("csim",13),L("csmt",13),
	L("ctsc",15),L("ctug",11),L("cval",12),L("cwct",23),L("cwtt",20),L("d3hs",13),L("dD3C",22),L("dabp",50),
	L("daol",17),L("dapK",7),L("dapi",10),L("dcas",10),L("dcbp",17),L("dcdb",16),L("ddaF",38),L("deda",12),
	L("dedp",9),L("detb",23),L("dgpK",9),L("dhon",75),L("dihk",8),L("dkba",10),L("dlbt",10),L("dlhs",10),
	L("dnar",6),L("dnb@",12),L("dnbn",16),L("dneK",3),L("dner",9),L("dnes",12),L("dnim",20),L("dnws",9),
	L("dolq",10),L("dplk",6),L("dprd",30),L("dpsf",13),L("dpsm",20),L("dram",17),L("drug",10),L("dulb",10),
	L("dxam",20),L("dylp",14),L("dzid",6),L("eafH",7),L("ebac",6),L("ebcp",6),L("ebpO",13),L("edis",7),
	L("eerf",13),L("eesd",12),L("efcp",13),L("efil",20),L("egar",10),L("egas",7),L("ehba",13),L("ehtH",7),
	L("ekba",9),L("elet",8),L("emba",5),L("emtt",16),L("enb@",10),L("eniv",14),L("epmc",30),L("epyt",34),
	L("erct",9),L("ergo",4),L("erif",14),L("erob",4),L("ertp",4),L("erus",13),L("esed",37),L("etar",38),
	L("evac",4),L("evas",17),L("evrp",18),L("ezid",11),L("fd3V",37),L("fhba",8),L("fhga",7),L("filC",21),
	L("filS",16),L("filb",14),L("fkba",9),L("flaP",193),L("fmcp",12),L("fmts",9),L("fmtt",10),L("fnb@",9),
	L("fniG",16),L("fniP",11),L("fnic",14),L("fnig",9),L("fplk",12),L("frgn",33),L("fubt",23),L("fubw",29),
	L("fvni",20),L("fvrp",18),L("galp",6),L("gamS",6),L("gamp",17),L("gapS",15),L("gard",6),L("gdwt",7),
	L("glsd",6),L("gnDL",7),L("gnbo",10),L("gndl",12),L("gnip",4),L("gnvs",11),L("goc@",17),L("gof-",25),
	L("gorp",8),L("grdb",10),L("grdg",6),L("grdr",7),L("grfr",13),L("grps",6),L("gsba",14),L("guls",8),
	L("hcra",8),L("hkps",33),L("hmba",20),L("hrba",12),L("hsTG",12),L("hsac",11),L("hsba",11),L("hscp",20),
	L("hsyp",11),L("hted",17),L("htel",5),L("htlm",8),L("htre",15),L("httF",49),L("httP",190),L("ibaK",20),
	L("ibaS",19),L("ifna",6),L("igol",5),L("imaf",8),L("imzM",14),L("ipam",15),L("ipmc",19),L("isys",23),
	L("ivni",7),L("ivob",19),L("j_mm",7),L("jbov",18),L("jdiw",12),L("jdwf",15),L("kabM",13),L("kacd",6),
	L("kace",6),L("kacf",10),L("kauq",5),L("kcfa",11),L("kcin",8),L("kcor",4),L("kcta",7),L("keps",13),
	L("klat",7),L("knTG",5),L("knar",5),L("krce",13),L("krcr",10),L("krmi",6),L("krmt",7),L("la2p",5),
	L("laaj",6),L("laeh",4),L("lats",5),L("latt",7),L("laws",14),L("lawv",8),L("laww",12),L("layp",5),
	L("lbog",9),L("lcnc",6),L("lcol",15),L("lcsK",11),L("ldrk",25),L("ledK",6),L("lewj",10),L("lfda",11),
	L("lffa",5),L("lfon",17),L("lfps",11),L("lftt",17),L("lgns",29),L("liam",13),L("liba",9),L("lift",42),
	L("likc",9),L("likn",15),L("llab",11),L("lldG",13),L("llff",20),L("lluc",18),L("lmnK",8),L("lnb@",15),
	L("lort",5),L("losd",9),L("lpsK",4),L("lrpn",14),L("lrps",7),L("lrtf",8),L("lrtn",17),L("lsTG",9),
	L("lspn",14),L("lstt",23),L("ltcK",4),L("lvlb",43),L("lwrf",8),L("maGJ",16),L("ma_G",11),L("macc",13),
	L("madf",26),L("maet",27),L("magG",11),L("magH",6),L("magc",39),L("magd",20),L("magj",21),L("magl",18),
	L("mags",18),L("mang",9),L("mann",21),L("manp",19),L("manr",9),L("mans",20),L("mats",16),L("mciF",45),
	L("mdTG",10),L("mdia",20),L("mdlB",17),L("medr",15),L("memS",14),L("mesf",20),L("mfx@",17),L("misn",18),
	L("mmus",12),L("mnlp",13),L("mohK",4),L("mrfe",13),L("mrff",8),L("mrhc",5),L("mrof",10),L("mron",17),
	L("mrws",12),L("mser",19),L("mt_G",15),L("mtse",10),L("mtsf",12),L("mtsl",3),L("munp",11),L("mv_G",13),
	L("mvrp",123),L("mwcp",16),L("myek",12),L("mzwm",28),L("naem",10),L("namj",14),L("nbat",14),L("ncSG",10),
	L("ndrg",8),L("necs",30),L("nfac",13),L("nfte",13),L("niks",13),L("nilf",14),L("niml",21),L("nioj",4),
	L("nit@",18),L("niwm",8),L("njlp",20),L("nlbF",29),L("nmbf",12),L("nmod",11),L("nmtt",10),L("nmuh",5),
	L("nofp",9),L("nomd",9),L("npoK",4),L("nrot",7),L("nrwd",16),L("nser",29),L("ntil",9),L("ntlc",15),
	L("nts@",24),L("nuat",6),L("nugd",4),L("nugf",9),L("nwdK",10),L("oMeD",9),L("oalf",5),L("ocMS",17),
	L("ogol",6),L("oham",8),L("olah",13),L("olis",18),L("ollp",18),L("omzM",15),L("onGJ",24),L("ongi",19),
	L("onyd",18),L("oohH",6),L("opit",18),L("orez",10),L("oryp",4),L("otog",5),L("owlp",14),L("oyek",16),
	L("p1TG",13),L("p1_g",28),L("pacK",4),L("palk",10),L("pamb",20),L("pamd",20),L("paml",15),L("pavi",23),
	L("paws",18),L("pazb",6),L("pcas",6),L("pctt",8),L("pezH",10),L("piks",11),L("plfa",5),L("plfd",7),
	L("plff",10),L("plfl",5),L("pmTG",8),L("pm_g",26),L("pmcc",15),L("pmcd",9),L("pmcj",9),L("pmcs",37),
	L("pmdF",38),L("pmdP",110),L("pmlF",36),L("pmlP",149),L("pmoc",28),L("pmon",15),L("pmts",11),L("polf",9),
	L("pord",4),L("ppam",19),L("proc",12),L("prts",69),L("prvn",12),L("psaa",9),L("psac",17),L("psap",14),
	L("psbK",9),L("pscp",18),L("pshw",7),L("psla",8),L("psps",5),L("psts",17),L("pton",18),L("pups",8),
	L("purg",8),L("pwsF",21),L("pwsP",345),L("pxef",9),L("pxeu",11),L("pytc",15),L("pytg",20),L("qrmj",7),
	L("qrps",9),L("rD3C",7),L("rabh",10),L("rabm",8),L("rabs",12),L("racs",14),L("raeC",23),L("raeS",11),
	L("raeb",7),L("rahc",7),L("ramH",7),L("rapf",13),L("ratj",18),L("rcCR",17),L("rcon",40),L("rcps",8),
	L("rcsb",17),L("rcse",5),L("rcsg",13),L("rcsm",48),L("rcst",11),L("rcsx",20),L("rctt",10),L("rdbO",16),
	L("rdba",10),L("rdlp",31),L("rdra",8),L("rdro",6),L("rePS",52),L("rgos",11),L("rhcd",25),L("rhce",14),
	L("rhcn",20),L("rhcr",25),L("rhcs",24),L("rhsj",12),L("rhss",14),L("rhwp",15),L("riaC",16),L("riaS",13),
	L("ricf",16),L("rifC",12),L("rifM",6),L("rifS",10),L("rifb",12),L("rifd",10),L("riff",20),L("rifr",12),
	L("rifs",12),L("rips",26),L("risH",7),L("rksf",18),L("rlff",21),L("rlmf",5),L("rofM",12),L("rofj",10),
	L("rofs",16),L("rpsa",40),L("rpsi",6),L("rpsn",37),L("rrel",24),L("rrus",22),L("rtcP",171),L("rtem",11),
	L("rter",10),L("rton",6),L("rtsS",16),L("ruah",12),L("rvdF",45),L("rvdP",176),L("rwsp",16),L("rxtP",211),
	L("ryek",43),L("saep",7),L("sbcp",9),L("sbon",41),L("sbvr",17),L("sd3F",23),L("sd3P",221),L("serF",42),
	L("serP",165),L("sert",39),L("sfba",8),L("siva",13),L("slba",11),L("sles",22),L("slio",9),L("smaj",5),
	L("smhT",14),L("snTG",5),L("sniK",6),L("sohe",8),L("sohf",8),L("solc",5),L("spam",12),L("srep",10),
	L("ssap",24),L("stpo",14),L("suam",17),L("sumd",13),L("svob",13),L("swap",5),L("swct",21),L("swpK",5),
	L("swpn",28),L("tHPS",12),L("taed",5),L("tahc",11),L("tber",87),L("tbsh",6),L("tclc",12),L("td2V",49),
	L("tedg",41),L("teni",20),L("terK",6),L("tesg",20),L("tfir",12),L("tflK",10),L("tflM",9),L("tfsK",5),
	L("tfyp",7),L("tgrK",11),L("tgrM",10),L("thcK",17),L("thci",15),L("tiaw",26),L("tiuq",14),L("tixe",8),
	L("tlaK",3),L("tlae",14),L("tlfd",61),L("tneK",12),L("tnem",5),L("tnfj",9),L("tnof",13),L("tntK",5),
	L("tntr",12),L("tohs",11),L("torp",12),L("tpMS",9),L("tpmc",13),L("tpoc",28),L("tpog",23),L("tpok",23),
	L("tpon",22),L("tpos",20),L("tpre",5),L("trbA",5),L("trcj",11),L("trhs",40),L("trop",32),L("trpx",34),
	L("trts",14),L("tsd@",17),L("tsg@",12),L("tshg",5),L("tsih",14),L("tslg",13),L("tslj",21),L("tslm",22),
	L("tslp",15),L("tsls",19),L("tsoc",11),L("tsor",28),L("tsrk",30),L("tsts",12),L("tsuc",6),L("tsyp",11),
	L("ttat",6),L("ttsr",20),L("tugt",9),L("tuhj",3),L("tum@",14),L("tuqb",13),L("tuqh",13),L("txen",4),
	L("txtc",20),L("uTMG",22),L("ucas",9),L("ugpK",7),L("umdh",47),L("unem",19),L("unmx",32),L("uot@",19),
	L("urcp",13),L("uslH",11),L("uslp",16),L("vD3C",7),L("vasq",10),L("vdab",28),L("vdan",27),L("vedG",10),
	L("verp",8),L("vird",17),L("vlCR",9),L("vllp",18),L("vorp",19),L("vpms",26),L("vrdG",15),L("vrdc",14),
	L("vrpc",18),L("vrps",8),L("vrts",18),L("vsbo",8),L("wdts",9),L("weiv",26),L("wfhg",8),L("wgac",7),
	L("wlca",6),L("wlce",7),L("wlcf",7),L("wobf",8),L("wobr",7),L("wpcp",11),L("wrif",8),L("wvrp",14),
	L("xaml",21),L("xcsw",60),L("xdts",9),L("xetm",22),L("xifa",42),L("xifd",9),L("xpam",11),L("xpin",115),
	L("xrdw",47),L("xtmF",40),L("xtmP",170),L("ycro",5),L("ycrp",4),L("ycsw",60),L("yctt",19),L("yder",30),
	L("ydts",9),L("yeki",17),L("ykDC",17),L("ylpm",15),L("ylpr",15),L("yrdw",44),L("yrtp",27),L("yzid",10),
	L("zbba",13),L("zepa",7),L("zepd",6),L("zepe",6),L("zepf",5),L("zerf",6),L("zidf",3),L("ziwg",14),
	L("ziwp",8),L("ziwt",7),L("zles",14),L("zorf",13),L("zwtt",8),
];

private alias N=ReferenceName;
immutable ReferenceName[] referenceNames=[
	N("0awc","Jadugarr"),N("0dwc","The Ragman"),N("0ewc","Abraxus"),N("0fwc","Ambassador Buta"),N("0lwc","Shakti"),N("1awc","Seerix"),
	N("1dwc","Acheron"),N("1ewc","Mithras"),N("1fwc","Grakkus"),N("1lwc","Yogo"),N("2awc","Marduk"),N("2dwc","Sorcha"),
	N("2ewc","Eldred"),N("2fwc","Charlotte"),N("2lwc","Hachimen"),N("EHTH","Faestus"),N("RAMH","Astaroth"),N("ahcr","Sylph"),
	N("alab","Squall"),N("amuh","Ranger"),N("bobs","Brainiac"),N("cara","Scarab"),N("cbab","Mutant"),N("craa","Vortick"),
	N("craf","Tickferno"),N("crpd","Netherfiend"),N("ctug","Abomination"),N("dcas","Sac Doctor"),N("dplk","Fallen"),N("dzid","Scythe"),
	N("eafH","Thestor"),N("ehtH","Faestus"),N("fplk","Flame Minion"),N("gard","Rhinok"),N("glsd","Necryl"),N("grdb","Silverback"),
	N("grdg","Dragon"),N("grdr","Phoenix"),N("grps","Seraph"),N("guls","Basilisk"),N("imaf","Familiar"),N("kacd","Blight"),
	N("kace","Ikarus"),N("kacf","Pyrodactyl"),N("lbog","Frostwolf"),N("llab","Boulderdash"),N("lort","Troll"),N("lrps","Gremlin"),
	N("lrtf","Firefist"),N("magH","Gammel"),N("mtse","Jabberocky"),N("mtsl","Ent"),N("nmuh","Druid"),N("nomd","Hellmouth"),
	N("nugd","Styx"),N("nugf","Warmonger"),N("oham","Manahoar"),N("oohH","Toldor"),N("palk","Earthfling"),N("pazb","Locust"),
	N("pezH","Sara Bella"),N("plfd","Deadeye"),N("plff","Pyromaniac"),N("plfl","Gnome"),N("raeb","Taurock"),N("ramH","Gangrel"),
	N("rdbO","Dragon Hatchling"),N("rgos","Storm Giant"),N("risH","Sirocco"),N("saep","Peasant"),N("sohe","Gargoyle"),N("sohf","Spitfire"),
	N("tbsh","Shrike"),N("tnem","Zyzyx"),N("tshg","Ghost"),N("uslH","Lord Surtur"),N("wlca","Flurry"),N("wlce","Flummox"),
	N("wlcf","Bombard"),N("ycro","Trogg"),N("ycrp","Yeti"),N("zepa","Snowman"),N("zepd","Zombie"),N("zepe","Farmer"),
	N("zepf","Slave"),N("zidf","Cog"),
];

private immutable int[char[4]] lengthByTag;
private immutable string[char[4]] nameByTag;
shared static this(){
	int[char[4]] lengths;
	foreach(ref entry;referenceLengths) lengths[entry.tag]=entry.length;
	lengthByTag=cast(immutable)lengths;
	string[char[4]] names;
	foreach(ref entry;referenceNames) names[entry.tag]=entry.name;
	nameByTag=cast(immutable)names;
}

/// number of characters of a text of the language files, or -1 if there is no such text
int referenceTextLength(char[4] tag){
	if(auto length=tag in lengthByTag) return *length;
	return -1;
}
/// name of a creature or wizard, or null
string referenceNameOf(char[4] tag){
	if(auto name=tag in nameByTag) return *name;
	return null;
}
