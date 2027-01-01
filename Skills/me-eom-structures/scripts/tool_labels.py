"""The label a generated map keeps for a setting.

A map copies the tool's own label. The exceptions are here, each with its
reason; such a setting is shown by its identifier.
"""

# FIT and MFIT give the hidden item `FwUpdEnable` the label of its neighbour
# `HideMEBxFwUpdCtrl`, whose sense is the opposite: "Yes" would read as "the
# update is hidden". Only this exact wording is dropped, so a label the tool
# corrects later is kept.
WRONG_LABELS = {("FwUpdEnable", "Hide MEBx Firmware Update Control")}


def kept_label(setting):
    """The label to write, or None where the identifier says it all."""
    label = setting.get("label")
    if not label or label == setting["name"]:
        return None
    return None if (setting["name"], label) in WRONG_LABELS else label
