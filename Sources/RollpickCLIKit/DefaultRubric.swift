import Foundation

enum DefaultRubric {
    static let json = #"""
{
  "version": "1.1",
  "model": "gemini-decision-1",
  "resolution": "high",
  "hardGates": [
    {
      "id": "eyes_closed",
      "instructions": "Does the primary human subject have closed eyes, or are the eyes obscured in a way that appears unintended and materially weakens the photograph?",
      "criteria": {
        "true_description": "The primary subject's eyes are fully closed, nearly closed, hidden by hair or motion, or turned away enough that the frame feels like a missed portrait moment. Blinking during a pose counts as true.",
        "false_description": "The primary subject's eyes are visible and appropriately open, including eyes narrowed by a genuine smile or laugh; faces are too small or distant for eyes to matter; the subject is not human; eyes are not relevant to the image; or any occlusion is clearly intentional and aesthetically successful."
      },
      "threshold": 0.82,
      "qualityWeight": 0.22
    },
    {
      "id": "unintended_blur",
      "instructions": "Does unintended motion blur, missed focus, camera shake, or a low-quality capture make the main subject or essential detail visibly soft?",
      "criteria": {
        "true_description": "Important facial features, the primary subject, or the key detail lacks crisp edges because of missed focus, shake, subject motion, heavy noise reduction, or a defective capture. Intentional background blur is not a defect.",
        "false_description": "The main subject is acceptably sharp for the photograph's intent, or blur is clearly intentional panning, motion design, shallow depth of field, atmospheric softness, or an artistic effect that does not harm the key subject."
      },
      "threshold": 0.78,
      "qualityWeight": 0.18
    },
    {
      "id": "edge_distraction",
      "instructions": "Is there a strong distracting object, body part, bright patch, or visual element cut off at the frame edge that pulls attention away from the subject?",
      "criteria": {
        "true_description": "A bright sign, half-person, limb, pole, vehicle, hand, or high-contrast object intersects an edge or corner strongly enough that a viewer's eye is pulled away from the main subject. Minor unobtrusive background texture does not count.",
        "false_description": "Frame edges are clean or only contain subdued environmental context, and any cropped element is intentional, balanced, or too weak to distract from the subject."
      },
      "threshold": 0.76,
      "qualityWeight": 0.08
    },
    {
      "id": "severe_exposure_failure",
      "instructions": "Does severe underexposure, overexposure, or clipped color destroy important subject detail or make the photograph unusable?",
      "criteria": {
        "true_description": "Faces or the primary subject are crushed to black, blown to white, badly color-clipped, or affected by exposure errors so severe that normal editing cannot plausibly recover the important detail.",
        "false_description": "Important tones retain usable detail, or high-key, low-key, silhouettes, specular highlights, and deep shadows are intentional and aesthetically controlled."
      },
      "threshold": 0.84,
      "qualityWeight": 0.18
    },
    {
      "id": "accidental_shot",
      "instructions": "Does the frame look like an accidental shutter press, test frame, obstructed lens, or otherwise unintended capture rather than a deliberate photograph?",
      "criteria": {
        "true_description": "The image is dominated by a finger or object over the lens, an unreadable blur while walking, the ground or sky without compositional intent, a black or white misfire, or an obvious technical test with no photographic value.",
        "false_description": "The frame shows deliberate subject placement or intentional abstraction, even if unconventional, imperfect, or part of a burst sequence."
      },
      "threshold": 0.88,
      "qualityWeight": 0.08
    }
  ],
  "aestheticScores": [
    {
      "id": "composition",
      "instructions": "Rate the strength and clarity of the composition, independent of technical exposure or focus defects already covered by the hard gates.",
      "weight": 0.30,
      "levels": [
        {
          "score": 0,
          "description": "No clear subject or visual structure; framing feels accidental, cramped, or confusing, and cropping cannot plausibly improve it."
        },
        {
          "score": 1,
          "description": "A recognizable subject exists, but placement, cropping, horizon, spacing, or competing shapes substantially weaken the image."
        },
        {
          "score": 2,
          "description": "Competent, understandable composition with a clear subject; framing is functional but ordinary or slightly awkward."
        },
        {
          "score": 3,
          "description": "Strong subject placement, clean visual hierarchy, effective use of negative space, lines, layers, or framing; only minor refinements are missing."
        },
        {
          "score": 4,
          "description": "Exceptional composition with deliberate geometry, balance, depth, gesture, or negative space; the frame feels intentional and visually memorable."
        }
      ]
    },
    {
      "id": "lighting_mood",
      "instructions": "Rate the quality of light, color, contrast, and atmosphere as they support the subject and mood.",
      "weight": 0.25,
      "levels": [
        {
          "score": 0,
          "description": "Light or color actively ruins the image: muddy mixed color, harsh unpleasant contrast, flat dullness, or atmosphere that hides the subject without intent."
        },
        {
          "score": 1,
          "description": "Weak or unflattering light with limited dimension, distracting color, or contrast that makes the photograph feel unfinished."
        },
        {
          "score": 2,
          "description": "Serviceable natural or artificial light; the subject is visible and mood is coherent, though neither light nor color adds much distinction."
        },
        {
          "score": 3,
          "description": "Pleasing directional light, controlled contrast, harmonious color, or a clear atmosphere that meaningfully supports the subject."
        },
        {
          "score": 4,
          "description": "Beautiful, distinctive light or color design with strong mood, depth, separation, or atmosphere; the lighting itself is a major reason to keep the frame."
        }
      ]
    },
    {
      "id": "moment_expression",
      "instructions": "Rate the emotional truth, gesture, timing, expression, or narrative significance of the captured moment.",
      "weight": 0.25,
      "levels": [
        {
          "score": 0,
          "description": "No meaningful moment: awkward timing, lifeless pose, obscured gesture, or an expression that undermines the subject."
        },
        {
          "score": 1,
          "description": "A weak or transitional moment with muted expression, poor timing, or gesture that only partly communicates the scene."
        },
        {
          "score": 2,
          "description": "A credible but ordinary moment; expression and timing are acceptable without being especially revealing or memorable."
        },
        {
          "score": 3,
          "description": "A strong, genuine moment with clear expression, gesture, interaction, or narrative timing that rewards viewing."
        },
        {
          "score": 4,
          "description": "A decisive, emotionally resonant moment with exceptional expression, gesture, interaction, anticipation, or storytelling force."
        }
      ]
    },
    {
      "id": "keeper_impact",
      "instructions": "Rate the overall keep-or-delete impact of the photograph after considering subject appeal, uniqueness, emotional pull, and whether it deserves space in a final edit.",
      "weight": 0.20,
      "levels": [
        {
          "score": 0,
          "description": "No keeper value beyond documentation; a viewer would not miss it if deleted."
        },
        {
          "score": 1,
          "description": "Marginal value only as a backup or record; technically usable but visually or emotionally negligible."
        },
        {
          "score": 2,
          "description": "A plausible keeper for a complete set, but not strong enough to showcase or prioritize."
        },
        {
          "score": 3,
          "description": "A clear keeper with enough impact to include in a selective edit or share with others."
        },
        {
          "score": 4,
          "description": "A standout frame with immediate visual or emotional pull; likely to be a favorite, portfolio candidate, or definitive image from the shoot."
        }
      ]
    }
  ],
  "burstComparison": {
    "id": "burst_champion",
    "instructions": "Compare the surviving burst frames as a closed set and choose exactly one champion. Prioritize sharp eyes and facial micro-expression first, then gesture and body geometry, then composition, edge cleanliness, and lighting consistency. Ignore differences too small to notice at normal viewing size. If two frames are equivalent, choose the one with the cleaner frame edges and fewer cropped distractions.",
    "minimumFrames": 2,
    "maximumFrames": 6,
    "tieBreakers": [
      "sharpest visible eyes",
      "most natural expression",
      "strongest gesture or body geometry",
      "cleanest frame edges",
      "most balanced lighting"
    ]
  },
  "thresholds": {
    "hardRejectThreshold": 0.80,
    "minConfidence": 0.55,
    "pickMinScore": 0.62,
    "reviewMinScore": 0.48,
    "starCutoffs": {
      "1": 0.32,
      "2": 0.44,
      "3": 0.54,
      "4": 0.64,
      "5": 0.74
    }
  }
}
"""#
}
