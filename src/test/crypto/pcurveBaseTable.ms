import { readFile } from "std/fs";
import { pcurveBaseTablePath, pcurveBaseTableText, pcurveMathPath, pcurveMathText } from "../../../tools/crypto/genPcurveTables";

test "the committed p-256 and p-384 base tables are what msc run tools/crypto/genPcurveTables.ms writes from pcurve" {
	const committed = readFile(pcurveBaseTablePath);
	assert committed.ok;
	assert committed.value == pcurveBaseTableText();
}

test "the committed p-256 and p-384 parameters are what msc run tools/crypto/genPcurveTables.ms writes" {
	const committed = readFile(pcurveMathPath);
	assert committed.ok;
	assert committed.value == pcurveMathText();
}
