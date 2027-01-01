#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

// Install the layout normalisation subclass on a legacy tweak pane.
void PL27FixPreparePane(UIViewController *pane);

// Normalise the pane layout: inset the table into the visible detail column
// and repair legacy cell/header layout overlaps. Safe to call repeatedly.
void PL27FixLayout(UIViewController *pane);
