* ------------------------------------------------------------------
*    
*     This file contains the initialization to run the pipeline
*     for the COCOA Project
*                         
*-------------------------------------------------------------------

clear all
set more off
set maxvar 30000
set scheme white_tableau

* Define username
global suser = c(username)

* Emanuele (WB laptop)
else if (inlist("${suser}","wb562201", "WB562201")) {
	*Local directory of your project
	local swdLocal = "C:\Users\emanu\Documents\ghana_cocoa_potential\"
}

* Any other colleague
else if (inlist("${suser}","emanu")) {
	*Local directory of your project
	local swdLocal = "C:\Users\emanu\Documents\ghana_cocoa_potential\"
}

else {
	di as error "Configure work environment in init.do before running the code."
	error 1
}

* Define filepaths
global gsdProject="`swdLocal'"
global gsdDataRaw = "`swdLocal'/\Rawdata"
global gsdDo = "`swdLocal'/\Do"
global gsdTemp = "`swdLocal'/\Temp"
global gsdOutput = "`swdLocal'/\Output"

*If needed, install the necessary commands and packages 
local commands = "fs matchit freqindex savesome distinct confirmdir cfout readreplace winsor2 svygen mdesc labelmiss _gwtmean estout renvarlab keeporder gtools samplepps copydesc outdetect tabout spmap filelist unique multiline combineplot xtbreak tsspell"
foreach c of local commands {
	qui capture which `c' 
	qui if _rc!=0 {
		noisily di "This command requires '`c''. The package will now be downloaded and installed."
		qui ssc install `c'
	}
}
*Ipacheck is only used by users with access to raw data
qui capture which ipacheck
qui if _rc!=0 {
	noisily di "This command requires ipacheck. The package will now be downloaded and installed."
	net install ipacheck, all replace from("https://raw.githubusercontent.com/PovertyAction/high-frequency-checks/master")
}
*Github is required
qui capture which github
qui if _rc!=0 {
	noisily di "This command requires github. The package will now be downloaded and installed."
	net install github, from("https://haghish.github.io/github/")
}
*Weather command is required
qui capture which wxsum
qui if _rc!=0 {
	noisily di "This command requires weather. The package will now be downloaded and installed."
	net install wxsum, from("https://raw.githubusercontent.com/jdavidm/wxsum/master/") replace
}
