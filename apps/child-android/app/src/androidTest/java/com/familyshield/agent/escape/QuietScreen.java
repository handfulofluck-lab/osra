package com.familyshield.agent.escape;

import android.app.Activity;
import android.graphics.Color;
import android.os.Bundle;
import android.view.View;

/**
 * An app of its own package that only opens and then stands still, so Android has nothing to tell the service about it.
 * In Java, because the test package does not carry the Kotlin library.
 */
public class QuietScreen extends Activity {
    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        View still = new View(this);
        still.setBackgroundColor(Color.WHITE);
        setContentView(still);
    }
}
