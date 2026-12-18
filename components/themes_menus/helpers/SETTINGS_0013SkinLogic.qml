/**************************************************************************
Copyright (c) Continental AG and subsidiaries 2016
All rights reserved

The reproduction, transmission or use of this document or its contents is
not permitted without express written authority.
Offenders will be liable for damages. All rights, including rights created
by patent grant or registration of a utility model or design, are reserved.
***************************************************************************/
import QtQuick 2.0
import QtQuick.Layouts 1.1
import UiKit 1.0
import SettingsApi 1.0


// SETTINGS_0013
ListScreen {

    id: listScreen

    context: "SETTINGS_0013"
    title: "settings_1151_Label_SkinTitle"

    model: SettingsApi.ambianceListModel
    currentIndex: SettingsApi.selectedAmbianceIndex
    focusView: false

    listDelegate: ListDelegate {
        RadioButton {
            id: radioButton

            anchors.fill: parent

            checked: context.index === SettingsApi.selectedAmbianceIndex
            // >>> NACU 09-themes-menus
            // NAC UNCHAINED 09: slot 3 is labelled as theme 5 and slot 5 as theme 3 (the theme
            // module gives these two slots each other's look); slots 7 and 8 get names.
            text: {
                (context && context.model && context.model.display) ?
                            nacu09Label(context.model.display) :
                            "translation problem"
            }
            function nacu09Label(n) {
                var key = "settings_2571_Label_SkinName_" + SystemInfo.universeName + "_ambiance_%1"
                if (SystemInfo.universeName === "Pixel") {
                    var s = String(n)
                    if (s === "3") return label.tr(key).arg(5)
                    if (s === "5") return label.tr(key).arg(3)
                    if (s === "7") return label.tr("settings_2571_Label_SkinName").arg("SAPPHIRE")
                    if (s === "8") return label.tr("settings_2571_Label_SkinName").arg("CASHMERE")
                }
                return label.tr(key).arg(n)
            }
            // <<< NACU 09-themes-menus
            onClicked: SettingsApi.selectedAmbianceIndex = context.index
        }
    }

    Component.onCompleted: {
        SettingsApi.selectedAmbianceIndex = SettingsApi.currentAmbianceIndex
    }

    // Bottom Bar
    bottomArea: Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        height: Style.ambiance.fcb_footer_height
        color: Style.ambiance.global_footer_background_color

        FooterHeaderSeparator {
            id: separator

            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
        }

        IconButton {
            id: saveButton

            width: ScreenInfo.dpiPx(78)
            height: parent.height
            iconSource: "PICTO_Valider"

            onClicked: {
                SettingsApi.currentAmbianceIndex = SettingsApi.selectedAmbianceIndex
                screenManager.requestHide(prScreenID_Z4_0)
            }

            VerticalSeparator {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                visible: !saveButton.pressed
            }
        }
    }
}
