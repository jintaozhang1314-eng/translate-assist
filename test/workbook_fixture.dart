const sampleSheet = '''<?xml version="1.0" encoding="UTF-8"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
<row r="1"><c r="A1" t="inlineStr"><is><t>周任务</t></is></c></row>
<row r="3"><c r="B3" t="s"><v>0</v></c><c r="E3" t="s"><v>1</v></c><c r="G3" t="s"><v>2</v></c></row>
<row r="25" ht="25"><c r="B25" t="inlineStr"><is><t>排查脉冲线</t></is></c><c r="E25" t="inlineStr"><is><t>陈郑跃、张锦涛</t></is></c><c r="G25" s="30" t="s"><v>3</v></c></row>
<row r="39"><c r="B39" t="inlineStr"><is><t>试板确认</t></is></c><c r="E39" t="inlineStr"><is><t>张锦涛</t></is></c><c r="G39" s="45"/></row>
<row r="40"><c r="E40" t="inlineStr"><is><t>张锦涛</t></is></c><c r="H40" s="45"/></row>
<row r="42"><c r="E42" t="inlineStr"><is><t>张锦涛</t></is></c><c r="G42" t="inlineStr"><is><t>已有本人答复</t></is></c></row>
<row r="43"><c r="E43" t="inlineStr"><is><t>其他人</t></is></c><c r="G43" s="20"/></row>
</sheetData></worksheet>''';

const sampleStrings =
    '''<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
<si><t>任务内容</t></si><si><t>负责人</t></si><si><t>第 48 周进度</t></si>
<si><r><t>设备侧：</t></r><r><t>完成调整</t></r></si></sst>''';
